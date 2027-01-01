# The simulator of the Handrail test stack. See ../README.md
ARG PYTHON_IMAGE=python:3.13-slim
FROM ${PYTHON_IMAGE}
RUN apt-get update -q && apt-get install -y -q --no-install-recommends openssl openssh-client && rm -rf /var/lib/apt/lists/* \
    && pip install --no-cache-dir --disable-pip-version-check pyyaml==6.0.2 pg8000==1.31.2
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /sim
COPY world /sim/world
COPY verify /sim/verify
CMD ["python", "-m", "world"]
