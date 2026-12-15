# Runs Ansible and the checks; talks to the host's Docker daemon.
FROM python:3.13-slim
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
RUN apt-get update && apt-get install -y --no-install-recommends git ruby openssl
COPY requirements.txt /tmp/
RUN pip install --no-cache-dir -r /tmp/requirements.txt
