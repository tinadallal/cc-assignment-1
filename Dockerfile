# ---- Stage 1: builder ----
FROM python:3.12-slim AS builder
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---- Stage 2: final image ----
FROM python:3.12-slim
WORKDIR /app

# create the non-root user AND the data folder, owned by that user
RUN useradd --create-home --uid 10001 appuser \
 && mkdir /data \
 && chown appuser:appuser /data

# copy only the installed packages from stage 1 (no build leftovers)
COPY --from=builder /install /usr/local

# copy the app last, because it changes most often
COPY app.py .

# configuration comes from environment variables
ENV GREETING="Hello from the container" \
    DATA_DIR=/data \
    PORT=8000

USER appuser
EXPOSE 8000
CMD ["python", "app.py"]
