#!/bin/bash
set -euxo pipefail
exec > /var/log/pritunl-bootstrap.log 2>&1

REGION="${region}"
SECRET_ID="${secret_id}"
LOG_GROUP="${log_group}"

echo "[$(date)] Step 1: Update apt + install base packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y curl gnupg ca-certificates unzip jq

echo "[$(date)] Step 2: Install AWS CLI v2 (used to push secrets to Secrets Manager)"
curl -sSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install
rm -rf /tmp/aws /tmp/awscliv2.zip

echo "[$(date)] Step 3: Configure Pritunl + MongoDB apt repos"
mkdir -p /etc/apt/sources.list.d /usr/share/keyrings

curl -fsSL https://www.mongodb.org/static/pgp/server-7.0.asc \
  | gpg --dearmor -o /usr/share/keyrings/mongodb-server-7.0.gpg
echo "deb [signed-by=/usr/share/keyrings/mongodb-server-7.0.gpg] https://repo.mongodb.org/apt/ubuntu jammy/mongodb-org/7.0 multiverse" \
  > /etc/apt/sources.list.d/mongodb-org-7.0.list

curl -fsSL https://raw.githubusercontent.com/pritunl/pgp/master/pritunl_repo_pub.asc \
  | gpg --dearmor -o /usr/share/keyrings/pritunl.gpg
echo "deb [signed-by=/usr/share/keyrings/pritunl.gpg] https://repo.pritunl.com/stable/apt jammy main" \
  > /etc/apt/sources.list.d/pritunl.list

echo "[$(date)] Step 4: Install Pritunl + MongoDB + WireGuard"
apt-get update
apt-get install -y pritunl mongodb-org wireguard wireguard-tools

echo "[$(date)] Step 5: Enable + start services"
systemctl enable mongod pritunl
systemctl start mongod
sleep 5
systemctl start pritunl

echo "[$(date)] Step 6: Wait for Pritunl to initialise"
for i in {1..30}; do
  if pritunl default-password >/dev/null 2>&1; then
    break
  fi
  sleep 5
done

echo "[$(date)] Step 7: Capture bootstrap credentials"
DEFAULT_PASSWORD_OUT="$(pritunl default-password 2>/dev/null || true)"
ADMIN_USER="$(echo "$DEFAULT_PASSWORD_OUT" | awk -F': ' '/username/ {print $2}' | tr -d '\r\n ')"
ADMIN_PASS="$(echo "$DEFAULT_PASSWORD_OUT" | awk -F': ' '/password/ {print $2}' | tr -d '\r\n ')"
SETUP_KEY="$(pritunl setup-key 2>/dev/null | tr -d '\r\n ' || true)"

IMDS_TOKEN="$(curl -fsSL -X PUT 'http://169.254.169.254/latest/api/token' \
  -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')"
PUBLIC_IP="$(curl -fsSL -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" \
  http://169.254.169.254/latest/meta-data/public-ipv4 || echo unknown)"

echo "[$(date)] Step 8: Push credentials to Secrets Manager"
SECRET_JSON="$(jq -n \
  --arg user  "$ADMIN_USER" \
  --arg pass  "$ADMIN_PASS" \
  --arg key   "$SETUP_KEY" \
  --arg url   "https://$PUBLIC_IP" \
  '{admin_username: $user, admin_password: $pass, setup_key: $key, admin_url: $url}')"

aws secretsmanager put-secret-value \
  --region "$REGION" \
  --secret-id "$SECRET_ID" \
  --secret-string "$SECRET_JSON"

echo "[$(date)] Step 9: Install + configure CloudWatch Logs agent"
curl -sSL https://s3.amazonaws.com/amazoncloudwatch-agent/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb \
  -o /tmp/cw-agent.deb
dpkg -i /tmp/cw-agent.deb || apt-get install -fy
rm -f /tmp/cw-agent.deb

cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<EOF
{
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/var/log/pritunl.log",
            "log_group_name": "$LOG_GROUP",
            "log_stream_name": "{instance_id}/pritunl"
          },
          {
            "file_path": "/var/log/pritunl-bootstrap.log",
            "log_group_name": "$LOG_GROUP",
            "log_stream_name": "{instance_id}/bootstrap"
          },
          {
            "file_path": "/var/log/syslog",
            "log_group_name": "$LOG_GROUP",
            "log_stream_name": "{instance_id}/syslog"
          }
        ]
      }
    }
  }
}
EOF

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json

echo "[$(date)] Pritunl bootstrap complete."
