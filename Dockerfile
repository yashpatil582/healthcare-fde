# Healthcare FDE pipeline — dbt + DuckDB, run as a one-shot batch job.
FROM python:3.12-slim

# /app is the dbt project root. All paths (CSV reads via read_csv_auto,
# the warehouse.duckdb file, the reports dir) are resolved relative to it.
WORKDIR /app

# dbt lists git as a required dependency (checked by `dbt debug`), even though
# this project uses no dbt packages. Install it before the deps layer so this
# stays cached across application-code changes.
RUN apt-get update && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*

# DBT_PROFILES_DIR points dbt at the project-root profiles.yml (this repo
# keeps profiles.yml alongside dbt_project.yml rather than in ~/.dbt).
# PYTHONUNBUFFERED streams logs live during `docker compose up`.
ENV DBT_PROFILES_DIR=/app \
    PYTHONUNBUFFERED=1

# Install dependencies first so this layer is cached across code changes.
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

# Copy the dbt project, models, scripts, source data, report docs, and config.
# (.dockerignore keeps out .venv, target, logs, warehouse.duckdb, .git, etc.)
COPY dbt_project.yml profiles.yml ./
COPY models/ ./models/
COPY scripts/ ./scripts/
COPY data/ ./data/
COPY reports/ ./reports/

# Make the entrypoint executable regardless of host file mode.
RUN chmod +x scripts/run_pipeline.sh

# Run the full pipeline end-to-end. bash ships in the debian-slim base.
CMD ["bash", "scripts/run_pipeline.sh"]
