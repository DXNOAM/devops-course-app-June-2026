// Use the Jenkins build number to tag the image for this run.
def appname = "flask-aws-monitor"
def repo = "noamyonassi"
def appimage = "${repo}/${appname}"
def apptag = "${env.BUILD_NUMBER}"

// Set the namespace and workspace file used by the Helm render.
def qaNamespace = 'team-a'
def manifest = "${appname}.yaml"
// Publish the generated Flask manifest to the GitOps repository that Argo CD reads.
def gitopsRepo = 'https://github.com/DXNOAM/gitops.git'
def gitopsBranch = 'main'
def gitopsManifest = "systems/${qaNamespace}/qa/${appname}.yaml"

// Record the checked-out branch to decide whether Jenkins can publish to QA.
def sourceBranch

// Keep the build result available for the Slack notification outside the agent.
def buildStatus

// Keep the notification handling outside the agent so provisioning failures can be reported.
try {
    // Start a Kubernetes agent pod with a separate container for each build tool.
    podTemplate(containers: [
          containerTemplate(name: 'jnlp', image: 'jenkins/inbound-agent', ttyEnabled: true),
          containerTemplate(name: 'docker', image: 'docker:dind', ttyEnabled: true, privileged: true),
          containerTemplate(name: 'trivy', image: 'aquasec/trivy:latest', command: 'cat', ttyEnabled: true),
          containerTemplate(name: 'helm', image: 'alpine/helm:latest', command: 'cat', ttyEnabled: true)
      ])
      {
        // Use the workspace and tool containers belonging to this pod.
        node(POD_LABEL) {
            // Check out the job's configured revision and record its branch for QA eligibility.
            stage('checkout') {
                container('jnlp') {
                  sh '/usr/bin/git config --global http.sslVerify false'
                  def scmVars = checkout scm
                  sourceBranch = env.BRANCH_NAME ?: scmVars.GIT_BRANCH
                }
            } // end checkout

            // Run the source scan and image build concurrently to reduce build time.
            parallel(
                'FS Scan': {
                    // Fail this branch of the pipeline on high or critical filesystem findings.
                    stage('FS Scan') {
                        container('trivy') {
                            echo "Running Trivy File System scan..."
                            sh "trivy fs . --severity HIGH,CRITICAL --exit-code 1"
                        }
                    }
                },
                'Build': {
                    // Build and tag the image, then export it for the Trivy container to scan.
                    stage('Build Image') {
                        container('docker') {
                            echo "Waiting for Docker daemon to start..."
                            sleep 5

                            echo "Building docker image..."
                            // Refresh the base image and rerun Alpine package upgrades on every build.
                            sh "docker build --pull --no-cache -t ${appimage}:${apptag} ."
                            sh "docker tag ${appimage}:${apptag} ${appimage}:latest"

                            echo "Saving image to tarball for scanning..."
                            sh "docker save -o image.tar ${appimage}:${apptag}"
                        }
                    }
                }
            ) // end parallel

            // Scan the exported image for high or critical findings before using or publishing it.
            stage('Image Scan') {
                container('trivy') {
                    echo "Running Trivy Image scan..."
                    sh "trivy image --input image.tar --severity HIGH,CRITICAL --exit-code 1"
                }
            } // end image scan

            // Start the exact build image and use its Dockerfile health check to test /health.
            stage('Smoke Test') {
                container('docker') {
                    withEnv(["SMOKE_IMAGE=${appimage}:${apptag}"]) {
                        // Bound the entire smoke test, including Docker commands and cleanup.
                        timeout(time: 1, unit: 'MINUTES') {
                            sh '''
                                set -eu
                                # Test the local image and run its health check more often for this container.
                                container_id=$(docker create --pull=never --health-interval=1s "$SMOKE_IMAGE")
                                # Print diagnostics on failure and remove the temporary container on exit.
                                cleanup() {
                                    if [ "$?" -ne 0 ]; then
                                        docker logs "$container_id" >&2 || true
                                        docker inspect --format '{{json .State.Health}}' "$container_id" >&2 || true
                                    fi
                                    docker rm -f "$container_id" >/dev/null || true
                                }
                                trap cleanup EXIT

                                # Start the container and allow up to 30 readiness checks.
                                docker start "$container_id" >/dev/null
                                attempts=0
                                while [ "$attempts" -lt 30 ]; do
                                    state=$(docker inspect --format '{{.State.Status}}:{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container_id")
                                    case "$state" in
                                        running:healthy)
                                            # The Dockerfile health check reached /health successfully.
                                            echo 'Smoke test passed. /health is responding.'
                                            exit 0
                                            ;;
                                        running:starting|running:unhealthy)
                                            # A running application can still become ready on a later check.
                                            attempts=$((attempts + 1))
                                            sleep 1
                                            ;;
                                        *)
                                            # A stopped container or missing health check cannot pass.
                                            echo "Smoke test failed. Container state: $state" >&2
                                            exit 1
                                            ;;
                                    esac
                                done

                                echo 'Smoke test failed. /health did not become ready.' >&2
                                exit 1
                            '''
                        }
                    }
                }
            }

            // Authenticate with Jenkins-managed Docker Hub credentials and publish both tags.
            stage('push') {
                container('docker') {
                  echo "Pushing docker image to DockerHub..."
                  withCredentials([usernamePassword(credentialsId: 'dockerhub-credentials', passwordVariable: 'DOCKER_PASSWORD', usernameVariable: 'DOCKER_USERNAME')]) {
                      sh "echo \$DOCKER_PASSWORD | docker login -u \$DOCKER_USERNAME --password-stdin"
                      sh "docker push ${appimage}:${apptag}"
                      sh "docker push ${appimage}:latest"
                  }
                }
            } //end push

            // Render the QA manifest with the build-number tag that was just pushed.
            stage('Render Helm manifest') {
                container('helm') {
                    echo "Generating Helm template..."
                    sh "helm template ${appname} ./chart --namespace ${qaNamespace} --set-string pod.image=${appimage} --set-string pod.tag=${apptag} > ${manifest}"
                }
            }

            // Write the rendered manifest to the GitOps path watched by Argo CD.
            stage('Publish QA manifest') {
                // Publish QA changes only for main branch builds outside pull requests.
                def mainBranches = ['main', 'origin/main', 'refs/heads/main', 'refs/remotes/origin/main']
                if (env.CHANGE_ID || !mainBranches.contains(sourceBranch)) {
                    echo "Skipping QA publication for ${sourceBranch ?: 'an unknown branch'}"
                    return
                }

                container('jnlp') {
                    // Pass GitOps paths and image details to the shell as environment variables.
                    withEnv([
                        "GITOPS_REPO=${gitopsRepo}",
                        "GITOPS_BRANCH=${gitopsBranch}",
                        "GITOPS_MANIFEST=${gitopsManifest}",
                        "RENDERED_MANIFEST=${manifest}",
                        "BUILD_IMAGE=${appimage}",
                        "BUILD_IMAGE_TAG=${apptag}"
                    ]) {
                        // Use a separate GitOps credential for cloning and pushing the manifest.
                        withCredentials([gitUsernamePassword(credentialsId: 'gitops-credentials', gitToolName: 'Default')]) {
                            sh '''
                                set -eu
                                # Keep the shallow checkout separate and remove it when the shell exits.
                                gitops_dir=$(mktemp -d .gitops-XXXXXX)
                                trap 'rm -rf -- "$gitops_dir"' EXIT

                                git -c http.sslVerify=true clone --depth 1 --branch "$GITOPS_BRANCH" --single-branch "$GITOPS_REPO" "$gitops_dir"
                                target="$gitops_dir/$GITOPS_MANIFEST"

                                for attempt in 1 2 3; do
                                    base_head=$(git -C "$gitops_dir" rev-parse HEAD)

                                    # Leave QA on the newer image if this build finished out of order.
                                    if [ -f "$target" ]; then
                                        published_image=$(awk '$1 == "image:" { gsub(/"/, "", $2); print $2; exit }' "$target")
                                        published_tag=${published_image#"$BUILD_IMAGE:"}
                                        case "$published_tag" in
                                            # Compare tags only when the existing image has a numeric build tag.
                                            ''|*[!0-9]*) ;;
                                            *)
                                                if [ "$BUILD_IMAGE_TAG" -lt "$published_tag" ]; then
                                                    echo "QA already has newer build $published_tag; skipping build $BUILD_IMAGE_TAG."
                                                    exit 0
                                                fi
                                                ;;
                                        esac
                                    fi

                                    # Stage only the QA manifest and skip an empty commit.
                                    mkdir -p "$(dirname "$target")"
                                    cp "$RENDERED_MANIFEST" "$target"
                                    git -C "$gitops_dir" add -- "$GITOPS_MANIFEST"
                                    if git -C "$gitops_dir" diff --cached --quiet -- "$GITOPS_MANIFEST"; then
                                        echo "QA manifest already matches build $BUILD_IMAGE_TAG."
                                        exit 0
                                    fi

                                    # Commit and push the changed manifest for Argo CD to pick up.
                                    git -C "$gitops_dir" -c user.name=Jenkins -c user.email=jenkins@users.noreply.github.com commit -m "Deploy $BUILD_IMAGE:$BUILD_IMAGE_TAG to QA"
                                    if git -C "$gitops_dir" -c http.sslVerify=true push origin "HEAD:refs/heads/$GITOPS_BRANCH"; then
                                        exit 0
                                    else
                                        push_status=$?
                                    fi

                                    # A concurrent push can move the remote branch ahead of the commit we used.
                                    if [ "$attempt" -eq 3 ] || ! git -C "$gitops_dir" -c http.sslVerify=true fetch origin "$GITOPS_BRANCH"; then
                                        exit "$push_status"
                                    fi
                                    latest_head=$(git -C "$gitops_dir" rev-parse FETCH_HEAD)
                                    if [ "$latest_head" = "$base_head" ] ||
                                       ! git -C "$gitops_dir" merge-base --is-ancestor "$base_head" "$latest_head"; then
                                        exit "$push_status"
                                    fi

                                    # Retry from the new head in this temporary clone and check the live image tag again.
                                    echo "GitOps branch advanced during publication; retrying with the latest manifest."
                                    git -C "$gitops_dir" reset --hard "$latest_head"
                                done
                            '''
                        }
                    }
                }
            }
        }
    }
    // Use Jenkins' reported result when all pipeline stages have returned.
    buildStatus = currentBuild.currentResult
} catch (InterruptedException interruption) {
    // Let Jenkins handle cancellations and other interruptions.
    throw interruption
} catch (Throwable failure) {
    // Record the failure for Slack and rethrow it so Jenkins marks the run as failed.
    buildStatus = 'FAILURE'
    throw failure
} finally {
    // Send the recorded result and keep notification errors from changing the build result.
    if (buildStatus) {
        def colors = [SUCCESS: 'good', FAILURE: 'danger']
        catchError(buildResult: 'SUCCESS', catchInterruptions: false, message: 'Could not send the Slack build notification.') {
            slackSend(
                color: colors[buildStatus] ?: 'warning',
                message: "${appname} build #${apptag}: ${buildStatus} (<${env.BUILD_URL}|Open in Jenkins>)",
                failOnError: true
            )
        }
    }
}
