FROM python:3.13-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app
RUN pip install --no-cache-dir Flask==3.1.1 gunicorn==23.0.0
COPY app.py /app/app.py
USER 10001:10001
EXPOSE 18765
CMD ["sh", "-c", "exec gunicorn --workers 2 --bind 0.0.0.0:${PORT:-18765} --certfile /etc/cf-dns-manager/cert.pem --keyfile /etc/cf-dns-manager/key.pem app:app"]
