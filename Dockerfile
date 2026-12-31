ARG PYTHON_IMAGE=python:3.13-slim
FROM ${PYTHON_IMAGE}
COPY backend/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt
RUN mkdir /data && chown 10001:10001 /data
# 只打包 HTTP 入口及业务包，运行用户无需源码写权限。
WORKDIR /app
COPY --chmod=0444 backend/server.py ./
COPY backend/xiaolu/ ./xiaolu/
USER 10001:10001
ENV DB_PATH=/data/ledger.db
CMD ["python", "-Bu", "server.py"]
