FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka \
 && useradd --system --uid 10005 zeekloader

COPY ship.py /app/ship.py
USER zeekloader

CMD ["python", "/app/ship.py"]
