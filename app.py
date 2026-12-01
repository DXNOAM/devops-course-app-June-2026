# Read runtime settings from the environment and use Flask to define HTTP routes.
import os

from flask import Flask


# Create the Flask application that Gunicorn imports as app:app.
app = Flask(__name__)


# Serve a small HTML page for requests to the root URL.
@app.get("/")
def home():
    return "<!doctype html><html><body><h1>Hello DevOps World!</h1></body></html>\n"


# Return a lightweight JSON response for the Docker health check used by Jenkins.
@app.get("/health")
def health():
    return {"status": "ok"}


# Start Flask's development server when this file is run directly.
if __name__ == "__main__":
    port = int(os.environ.get("PORT", "5001"))
    app.run(host="0.0.0.0", port=port)
