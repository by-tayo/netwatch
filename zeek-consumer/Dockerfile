FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka "psycopg[binary]" \
 && useradd --system --uid 10004 zeekconsumer

COPY consume.py /app/consume.py
USER zeekconsumer

CMD ["python", "/app/consume.py"]
