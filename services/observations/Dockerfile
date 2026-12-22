FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PORT=8080
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && useradd --uid 10001 --create-home appuser
COPY mikshat_observations ./mikshat_observations
USER 10001
EXPOSE 8080
ENTRYPOINT ["python", "-m", "mikshat_observations"]
CMD ["serve"]
