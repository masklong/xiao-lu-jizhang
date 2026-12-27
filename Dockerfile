FROM python:3.13-slim
RUN mkdir /data && chown 10001:10001 /data
COPY --chown=10001:10001 --chmod=0444 backend/server.py /server.py
USER 10001:10001
ENV DB_PATH=/data/ledger.db
CMD ["python", "-Bu", "/server.py"]
