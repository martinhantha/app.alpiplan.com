# pg_dump must be at least the server version (postgres-alpiplan runs 16); raise both together.
FROM postgres:16-alpine

RUN apk add --no-cache bash aws-cli curl gzip

# Copy backup script
COPY backup.sh /usr/local/bin/backup.sh
RUN chmod +x /usr/local/bin/backup.sh

# Create cron log file
RUN touch /var/log/cron.log

# Default command is set by docker-compose (with crontab)
CMD ["crond", "-f"]
