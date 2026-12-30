FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka \
 && useradd --system --uid 10001 shipper

COPY ship.py /app/ship.py
USER shipper

CMD ["python", "/app/ship.py"]
