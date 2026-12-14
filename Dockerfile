FROM python:3.15-slim

WORKDIR /app

COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY . .

ENV PORT=8080

EXPOSE 8080

# Never run as root (v7.0.0; semgrep dockerfile missing-user, trivy DS002).
# python:*-slim has no unprivileged user, so create one; files stay root-owned,
# so the process can read the app but not rewrite it.
RUN useradd --system --uid 10001 --no-create-home app
USER app

CMD ["python", "src/main.py"]
