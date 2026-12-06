# Use the official Python 3.12 image on Alpine to keep the OS package set small.
FROM python:3.12-alpine3.24

# Apply security updates published since the base image was built.
RUN apk --no-cache upgrade

# Disable Python bytecode files, stream logs immediately, and set Gunicorn defaults.
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=5001 \
    GUNICORN_WORKERS=2 \
    GUNICORN_THREADS=4

# Run subsequent instructions from the application directory.
WORKDIR /app

# Install dependencies in a layer that can be reused when application code changes.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Create a dedicated runtime user and group with fixed numeric IDs.
RUN addgroup -S -g 10001 app \
    && adduser -S -D -H -u 10001 -G app -s /bin/false app

# Give the application user ownership of the source file.
COPY --chown=app:app app.py .

# Run the application as the dedicated non-root user.
USER 10001:10001

# Document the default HTTP port for the image.
EXPOSE 5001

# Allow extra startup time while Docker probes the local Flask health endpoint.
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
    CMD python -c "import os, urllib.request; urllib.request.urlopen('http://127.0.0.1:' + os.environ.get('PORT', '5001') + '/health', timeout=2)"

# Read the runtime settings and make Gunicorn the process that receives container signals.
CMD ["sh", "-c", "exec gunicorn --bind 0.0.0.0:${PORT:-5001} --workers ${GUNICORN_WORKERS:-2} --threads ${GUNICORN_THREADS:-4} --access-logfile - --error-logfile - app:app"]
