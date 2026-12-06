# Hello DevOps Flask Application

A small Flask application served by Gunicorn in Docker. The `chart` Helm
chart supports images published by Jenkins to Docker Hub and images built
locally inside Minikube.

- [Run the app with Docker](#run-with-docker)
- [Set up Jenkins and publish to QA](#jenkins-setup-and-stages)
- [Deploy a published image with Helm](#deploy-an-image-published-by-jenkins)
- [Build and deploy a local image in Minikube](#deploy-a-local-image-with-minikube)

## Endpoints

- `GET /` - displays `Hello DevOps World!`
- `GET /health` - returns `{"status":"ok"}`

The container listens on port `5001` by default and runs as a non-root user.
The image uses official Python 3.12 on Alpine 3.24 and installs the packages
pinned in `requirements.txt`.

Run commands from the project root, which contains `Dockerfile`, `app.py`,
and `chart`. Manual Helm examples use the release name `flask-monitor`;
Jenkins renders its manifest with the release name `flask-aws-monitor`.

## Jenkins image configuration

`Jenkinsfile` builds and pushes `noamyonassi/flask-aws-monitor:<BUILD_NUMBER>`
and also pushes the `latest` tag. The chart defaults to
`noamyonassi/flask-aws-monitor:latest` with `imagePullPolicy: Always`.

Jenkins renders the chart for the QA namespace with the exact image repository
and build tag, then writes the rendered manifests to a file.

```groovy
sh "helm template ${appname} ./chart --namespace ${qaNamespace} --set-string pod.image=${appimage} --set-string pod.tag=${apptag} > ${manifest}"
```

For example, build `42` generates a Deployment using
`noamyonassi/flask-aws-monitor:42`. Non-PR builds of `main` are eligible to
publish that manifest for Argo CD to sync to QA.

Compare which image and pull policy Kubernetes uses in each workflow.

| Setting | Chart default | Jenkins-generated manifest | Local Minikube arguments |
| --- | --- | --- | --- |
| `pod.image` | `noamyonassi/flask-aws-monitor` | `${appimage}` from `Jenkinsfile` | `flask-aws-monitor` |
| `pod.tag` | `latest` | `${apptag}` = Jenkins `BUILD_NUMBER` | `local` |
| `pod.pull_policy` | `Always` | `Always` | `IfNotPresent` |

`chart/values.yaml` supplies the defaults. The local Minikube commands below
override the image settings directly with `--set-string` and `--set`.
The `--set-string` arguments in Jenkins override the repository and tag
with the values used by `docker build` and `docker push`.

### Jenkins setup and stages

Configure a Jenkins Pipeline job with **Pipeline script from SCM**, select the
application repository, and set the script path to `Jenkinsfile`. The Jenkins
Kubernetes plugin needs a configured cloud that can start the agent Pod with
its privileged Docker-in-Docker container. Add the username/password credential
`dockerhub-credentials` with a Docker Hub username and an access token that can
push to `noamyonassi/flask-aws-monitor`.

Add a separate username/password credential named `gitops-credentials`,
using a GitHub username and a token with write access to `DXNOAM/gitops`.
The pipeline uses the Jenkins Git tool named `Default`.

The pipeline checks the image before publishing it and uses its build tag in the QA manifest.

1. Checks out the repository.
2. Runs a Trivy filesystem scan in parallel with building the image. Docker
   checks for a newer base image with `--pull` and uses `--no-cache` so the
   Dockerfile applies current Alpine package updates on each build.
3. Scans the built image from `image.tar`.
4. Starts a temporary container from the build-number image and polls the
   Dockerfile health check against `/health` up to 30 times within a one-minute
   timeout. A startup or health check failure stops publication. The
   shell's exit handler logs diagnostics on failure and attempts to remove the
   temporary container.
5. Pushes the build-number tag and `latest` to Docker Hub.
6. Renders `flask-aws-monitor.yaml` using the same build-number tag.
7. For non-PR builds of the application's `main` branch, commits and pushes
   the manifest to `systems/team-a/qa/flask-aws-monitor.yaml` on
   `DXNOAM/gitops:main`. Jenkins skips the commit if QA already has a newer
   build or the rendered manifest matches the published file. If a push fails
   and GitOps `main` has advanced, Jenkins rechecks the latest manifest
   before retrying. It makes up to three push attempts.

The Docker Hub stage can publish both image tags from any branch. The `main`
branch and pull request checks apply to the GitOps publication stage.

Both Jenkins scans use `--severity HIGH,CRITICAL --exit-code 1`. If either
scan reports a `HIGH` or `CRITICAL` finding, the build fails before Jenkins
pushes the image to Docker Hub or publishes the QA manifest to GitOps.

The GitHub Actions workflow in `.github/workflows/trivy.yaml` also scans
the repository on pushes, pull requests, and manual runs with the same flags.

`Jenkinsfile.docker` is an alternate pipeline. To run it, configure the
external Jenkins Shared Library `my-shared-library`, which provides the
`myLibrary` and `codeQuality` steps, and set the job's script path to
`Jenkinsfile.docker`. The library sources live outside this repository. The
alternate pipeline currently logs a placeholder in its unit test stage and
passes `develop` to its deployment step when `APP_DEBUG` is enabled.

### Slack build notifications

Install the [Jenkins Slack Notification plugin](https://plugins.jenkins.io/slack/).
Under **Manage Jenkins → System → Slack**, configure the workspace, select a
**Secret text** credential containing the Slack bot token, enable **Custom
Slack app bot user**, and set the default channel. Invite the bot to that
channel and use **Test Connection** to verify the Jenkins configuration.

On completion or failure, the pipeline sends the build result and a link to
the Jenkins run through `slackSend`. Jenkins handles interrupted runs directly.
Slack delivery errors appear in the Jenkins log and leave the build result intact.
If Jenkins reports `No such DSL method 'slackSend'`, check that the Slack
Notification plugin is installed and enabled on the controller.

### Connect Argo CD to the QA manifest

Install Argo CD with its ApplicationSet controller in the `argocd` namespace
and grant it read access to the GitOps repository. The `default` AppProject
must allow that source and the `team-a` destination namespace.
Make sure a successful non-PR Jenkins build of `main` has published
`systems/team-a/qa/flask-aws-monitor.yaml` to `DXNOAM/gitops:main`.

The Jenkins-rendered manifest includes an Ingress for `flask-monitor.local`
with class `nginx`. To route HTTP traffic through it, the QA cluster needs an
Ingress controller that serves the `nginx` IngressClass.

The [GitOps ApplicationSet](https://github.com/DXNOAM/gitops/blob/main/applicationsets/qa-applicationset.yaml)
defines that path as the source for `team-a-qa-flask-aws-monitor`. If Argo CD manages
the ApplicationSet through a parent Application, sync that parent. For a
direct installation, select the QA cluster context and apply the ApplicationSet
from the root of the GitOps checkout.

```bash
kubectl config current-context
kubectl apply -f applicationsets/qa-applicationset.yaml
```

The ApplicationSet enables automatic sync and creates the destination namespace
on demand. Verify that the Application is `Synced` and `Healthy`, then compare
the deployed image with the build tag Jenkins published to GitOps.

```bash
kubectl -n argocd get application team-a-qa-flask-aws-monitor
kubectl -n team-a get deployment flask-aws-monitor -o 'custom-columns=IMAGE:.spec.template.spec.containers[0].image'
```

## Prerequisites

- **Docker or Minikube workflow.** Install Docker and start the daemon. On
  Windows, use Docker Desktop with Linux containers. Install Minikube for a
  local Kubernetes cluster.
- **Manual Kubernetes deployment.** Install `kubectl` and Helm and configure
  access to the target cluster. Helm and `kubectl` use the active context's
  namespace when no namespace is specified. If you choose a different
  namespace, use `--namespace` consistently for install, verification,
  upgrades, and rollback.
- **HTTP checks.** The examples use `curl`. On Windows PowerShell, use
  `curl.exe` if `curl` resolves to `Invoke-WebRequest`.

For the Docker and Minikube workflows, check that the client can reach the
Docker daemon. Look for both `Client` and `Server` in the output.

```bash
docker version
```

## Run with Docker

Build and tag the image locally, then run the container with port `5001`
published on the host. Docker removes the stopped container because of `--rm`.

```bash
docker build --pull --no-cache -t flask-aws-monitor:local .
docker run --rm -p 5001:5001 flask-aws-monitor:local
```

Keep the container running and browse to <http://localhost:5001>. From a second
terminal, check the homepage and the JSON health response through the published port.

```bash
curl -fsS http://localhost:5001
curl -fsS http://localhost:5001/health
```

The health check returns `{"status":"ok"}`.

## Deploy an image published by Jenkins

Use this workflow after a Jenkins build has successfully pushed its image.
For Minikube, [start and select the local cluster](#1-start-and-verify-minikube).
For an existing cluster, select its `kubectl` context. This procedure creates
a manual Helm release named `flask-monitor`.

Replace `42` in both Helm commands that set `pod.tag` with the Jenkins build
number to deploy. Check the target cluster, lint the chart, preview the
manifests, and apply the release while waiting for it to become ready.

```bash
kubectl config current-context
helm lint ./chart
helm template flask-monitor ./chart --set-string pod.image=noamyonassi/flask-aws-monitor --set-string pod.tag=42
helm upgrade --install flask-monitor ./chart --reset-values --set-string pod.image=noamyonassi/flask-aws-monitor --set-string pod.tag=42 --wait --timeout 5m
```

The rendered Deployment and installed release should use
`noamyonassi/flask-aws-monitor:42`. Read the installed image and pull policy
from the Deployment and check whether the rollout completed.

```bash
kubectl get deployment flask-monitor -o 'custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,PULL_POLICY:.spec.template.spec.containers[0].imagePullPolicy'
kubectl rollout status deployment/flask-monitor
```

Then [forward the Service and check `/health`](#5-access-the-application-using-clusterip)
to verify that the application responds over HTTP. Rollout status reports the
Kubernetes Deployment state.

The initial install commands in this guide use `--reset-values` to select
the chart defaults plus the explicit overrides. On an existing release,
this resets previous custom settings. The configuration and update commands
below use `--reuse-values` to preserve them.

## Deploy a local image with Minikube

Run every command in this section from the directory that contains
`Dockerfile`, `app.py`, and `chart` (the project root). Ensure Docker,
Minikube, `kubectl`, and Helm are installed before continuing.

### 1. Start and verify Minikube

Check the Docker daemon, start Minikube with the Docker driver, and select
its `kubectl` context. List the nodes to check the cluster's readiness.

```bash
docker info
minikube start --driver=docker
minikube update-context
kubectl config use-context minikube
kubectl get nodes
```

The Minikube node must show `Ready` before continuing. This step is also
required when using Minikube to deploy an image published by Jenkins.

### 2. Build the image inside Minikube

Build the image in Minikube's container runtime and list the images visible
to the cluster. For a multi-node profile, add `--all` to `minikube image build`
so the image is available on every node.

```bash
minikube image build -t flask-aws-monitor:local .
minikube image ls
```

The image list should include this local repository and tag.

```text
docker.io/library/flask-aws-monitor:local
```

### 3. Validate and install the Helm chart

Lint and render the chart with the local image settings. Install or update
the release with the same settings and wait for Kubernetes to report readiness.

```bash
helm lint ./chart --set-string pod.image=flask-aws-monitor --set-string pod.tag=local --set pod.pull_policy=IfNotPresent
helm template flask-monitor ./chart --set-string pod.image=flask-aws-monitor --set-string pod.tag=local --set pod.pull_policy=IfNotPresent

helm upgrade --install flask-monitor ./chart --reset-values --set-string pod.image=flask-aws-monitor --set-string pod.tag=local --set pod.pull_policy=IfNotPresent --wait --timeout 5m
```

Helm may print `Chart.yaml: icon is recommended` as an informational message.

These arguments select `flask-aws-monitor:local` with
`imagePullPolicy: IfNotPresent`, so Kubernetes can use the image built inside
Minikube without pulling it from Docker Hub. Without the image overrides,
the chart uses the published `noamyonassi/flask-aws-monitor:latest` image.

### 4. Verify the Deployment

Check the Deployment's image and pull policy, list the Pods and ConfigMap,
and confirm that the rollout finished.

```bash
kubectl get deployment flask-monitor -o 'custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,PULL_POLICY:.spec.template.spec.containers[0].imagePullPolicy'

kubectl get pods -l app=flask-monitor
kubectl get configmap flask-monitor-cm
kubectl rollout status deployment/flask-monitor
```

The Deployment should show the local image and a policy that allows Kubernetes
to use its cached copy.

```text
NAME            IMAGE                     PULL_POLICY
flask-monitor   flask-aws-monitor:local   IfNotPresent
```

### 5. Access the application using ClusterIP

Forward host port `5001` to port `5001` on the Service. If that port is already
in use, change the local side to `5002:5001` and use port `5002` in the URL.

```bash
kubectl port-forward service/flask-monitor 5001:5001
```

Keep the port-forward terminal open. In another terminal, check that `/health`
returns `{"status":"ok"}`. The homepage is available at <http://127.0.0.1:5001>.

```bash
curl -fsS http://127.0.0.1:5001/health
```

### 6. Optional: expose the application with a LoadBalancer

A `LoadBalancer` Service keeps its internal `ClusterIP` access and also adds an
external address. Update the installed release while preserving its image
and other settings.

```bash
helm upgrade flask-monitor ./chart --reuse-values --set service_type=LoadBalancer
```

Run the Minikube tunnel in a separate terminal so the host can reach the
Service's external address.

```bash
minikube tunnel
```

Enter your administrator password if requested. In another terminal, wait for
Kubernetes to assign the external address by watching the Service.

```bash
kubectl get service flask-monitor --watch
```

When the `EXTERNAL-IP` column is no longer `<pending>`, press `Ctrl+C` to stop
watching. Replace `YOUR_EXTERNAL_IP` with the displayed address to test
`/health` through the LoadBalancer.

```bash
curl -fsS http://YOUR_EXTERNAL_IP:5001/health
```

Open `http://YOUR_EXTERNAL_IP:5001` in a browser.

If `EXTERNAL-IP` remains `<pending>`, confirm that `minikube tunnel` is still
running. Stop a failed tunnel with `Ctrl+C`, then restart it with diagnostic
output to investigate address assignment.

```bash
minikube tunnel --cleanup --alsologtostderr -v=4
```

Keep the tunnel running while using the external address.
[Minikube access guide](https://minikube.sigs.k8s.io/docs/handbook/accessing/)

### 7. Access the application through Traefik (optional)

On Minikube 1.39 or later, enable the Traefik add-on and confirm that the
`traefik` IngressClass is available. If you already use the legacy `ingress`
add-on, follow the migration steps first. The upstream Ingress NGINX
controller used by that add-on has been retired.
[Traefik add-on guide](https://minikube.sigs.k8s.io/docs/handbook/addons/traefik/)
[Kubernetes retirement announcement](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)

```bash
minikube addons enable traefik
kubectl get ingressclass traefik
```

The chart creates an Ingress by default with class `nginx`. Set the class to
`traefik` for Minikube and keep the other release values. The explicit
`ingress.enabled=true` also enables Ingress on releases that saved `false`.

```bash
helm upgrade flask-monitor ./chart --reuse-values --set ingress.enabled=true --set-string ingress.class_name=traefik
```

Check the Ingress host and forward the Traefik HTTP Service to a local port.
This works without direct access to the Minikube node IP.

```bash
kubectl get ingress flask-monitor
kubectl -n kube-system port-forward service/traefik 8080:80
```

With the port-forward running, send the configured `Host` header from another
terminal and check for `{"status":"ok"}`. For another cluster, use the class
and address provided by its Ingress controller.

```bash
curl -fsS -H 'Host: flask-monitor.local' http://127.0.0.1:8080/health
```

## Helm configuration

The table shows the default values and which part of the release they control.

| Value | Default | Purpose |
| --- | --- | --- |
| `replicas` | `2` | Number of application Pods |
| `service_type` | `ClusterIP` | `ClusterIP`, `NodePort`, or `LoadBalancer` |
| `pod.image` | `noamyonassi/flask-aws-monitor` | Image repository |
| `pod.tag` | `latest` | Image tag; Jenkins overrides this with its build number |
| `pod.pull_policy` | `Always` | Container image pull policy |
| `pod.port` | `5001` | Service port |
| `pod.target_port` | `5001` | Container port and `PORT` environment variable |
| `config.gunicorn_workers` | `2` | Gunicorn worker processes |
| `config.gunicorn_threads` | `4` | Threads per worker |
| `ingress.enabled` | `true` | Whether to create an Ingress |
| `ingress.class_name` | `nginx` | Class provided by the installed Ingress controller. The Minikube example sets `traefik`. |
| `ingress.host` | `flask-monitor.local` | Ingress hostname |

Read the installed release's effective values, including chart defaults.

```bash
helm get values flask-monitor --all
```

For changes to an existing release, `--reuse-values` keeps its saved image,
Service, Ingress, and other settings unless explicitly overridden. See the
[Helm upgrade reference](https://helm.sh/docs/helm/helm_upgrade/) for value
override behavior.

The `flask-monitor-cm` ConfigMap supplies `PORT`, `GUNICORN_WORKERS`, and
`GUNICORN_THREADS` to the container. To update the Gunicorn configuration
while preserving the current image, Service, and Ingress settings, set only
the worker and thread counts.

```bash
helm upgrade flask-monitor ./chart --reuse-values --set config.gunicorn_workers=3 --set config.gunicorn_threads=4
```

The Deployment checksum changes automatically when the ConfigMap changes,
so Kubernetes creates replacement Pods with the updated environment variables.

## Deploy an updated application version

### Published Jenkins image

Run Jenkins again and replace `43` with the new build number to select the
published image. Check the rollout after applying the upgrade.

```bash
helm upgrade flask-monitor ./chart --reuse-values --set-string pod.image=noamyonassi/flask-aws-monitor --set-string pod.tag=43 --set pod.pull_policy=Always --wait --timeout 5m
kubectl rollout status deployment/flask-monitor
```

Changing `pod.tag` updates the Deployment and starts a rollout. Pushing a new
image to the registry's `latest` tag alone does not change the Deployment;
use the Jenkins build-number tag to select a specific version.

### Local Minikube image

After changing the application, build a new tag in Minikube and upgrade the
existing local Helm release. Changing the tag triggers a rollout and lets you
keep the previous image for rollback. Use a distinct tag for each build.

```bash
minikube image build -t flask-aws-monitor:local-2 .
helm upgrade flask-monitor ./chart --reuse-values --set-string pod.image=flask-aws-monitor --set-string pod.tag=local-2 --set pod.pull_policy=IfNotPresent --wait --timeout 5m
kubectl rollout status deployment/flask-monitor
```

## Troubleshooting

If Kubernetes is unreachable, check Docker, refresh the Minikube context,
and list the nodes to confirm that `kubectl` can reach the cluster.

```bash
docker info
minikube start --driver=docker
minikube update-context
kubectl config use-context minikube
kubectl get nodes
```

If a Pod shows `ImagePullBackOff`, compare the available and configured images
and read the Pod events for the pull error.

```bash
minikube image ls
kubectl get deployment flask-monitor -o 'custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,PULL_POLICY:.spec.template.spec.containers[0].imagePullPolicy'
kubectl describe pods -l app=flask-monitor
```

For the local workflow, confirm that `flask-aws-monitor:local` was built
inside Minikube and that the release uses that image with
`imagePullPolicy: IfNotPresent`. If you changed the tag, compare it with
`minikube image ls`. The [local Helm install example](#3-validate-and-install-the-helm-chart)
sets all three image values. For the Jenkins workflow, confirm that the
selected build tag was pushed successfully to
`noamyonassi/flask-aws-monitor` and that the cluster can pull it.

If a Pod shows `CrashLoopBackOff`, find its name and use it in place of
`POD_NAME`. Read the events and previous container logs. For a container with
no previous instance, run the logs command without `--previous`.

```bash
kubectl get pods -l app=flask-monitor
kubectl describe pod POD_NAME
kubectl logs POD_NAME --previous --tail=100
```

## Rollback

For a manual Helm release, select its original cluster and namespace. Choose
a previous revision from `helm history` and replace `REVISION` with its number.

```bash
helm history flask-monitor
helm rollback flask-monitor REVISION --wait --timeout 5m
kubectl rollout status deployment/flask-monitor
```

The rollback restores the Helm revision's configuration, including its
image tag. Keep the corresponding image available in Docker Hub or the
Minikube image store so replacement Pods can start with that version.

When a tag such as `local` or `latest` is reused for different builds, Helm
cannot restore its previous image contents. Use distinct version tags when
you need to roll back the application image.

For Argo CD–managed QA, restore the desired image tag in the GitOps manifest so
Argo CD syncs the rollback from Git.
