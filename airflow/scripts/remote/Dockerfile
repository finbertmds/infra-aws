# Local Airflow lab image: the digest-pinned official image plus pinned extra
# providers, installed with the official constraints file so every package
# matches the versions tested with this Airflow release ("Extending the image",
# Airflow docker-stack docs). Built on the node by airflow-lab-services.
ARG AIRFLOW_BASE_IMAGE
FROM ${AIRFLOW_BASE_IMAGE}

ARG AIRFLOW_VERSION
ARG CONSTRAINTS_URL

USER airflow
COPY requirements.txt /tmp/airflow-lab-requirements.txt
RUN pip install --no-cache-dir "apache-airflow==${AIRFLOW_VERSION}" \
      -r /tmp/airflow-lab-requirements.txt --constraint "${CONSTRAINTS_URL}"
