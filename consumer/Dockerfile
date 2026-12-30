FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka "psycopg[binary]" \
 && useradd --system --uid 10002 consumer

COPY consume.py /app/consume.py
USER consumer

CMD ["python", "/app/consume.py"]
