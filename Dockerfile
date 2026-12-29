ARG PYTHON_IMAGE=python:3.13-slim
FROM ${PYTHON_IMAGE}
RUN mkdir /data && chown 10001:10001 /data
COPY --chown=10001:10001 --chmod=0444 backend/server.py backend/ledger.py backend/validation.py backend/workspace.py backend/workspace_schema.py /
USER 10001:10001
ENV DB_PATH=/data/ledger.db
CMD ["python", "-Bu", "/server.py"]
