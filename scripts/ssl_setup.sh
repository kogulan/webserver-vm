#!/bin/bash

# Script to handle SSL setup based on user choice

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Shared helpers (sanitize_domain, colors)
source "$SCRIPT_DIR/utils.sh"

MODE=$1 # selfsigned, letsencrypt, or none
DOMAIN=$(sanitize_domain "$2")
EMAIL=$3
ACCESS_MODE=$4 # 1 for subdomains, 2 for ports

CERT_DIR="/opt/deploy/proxy/certs"
mkdir -p "$CERT_DIR"

if [ "$MODE" == "selfsigned" ]; then
    echo "Generating self-signed certificate for $DOMAIN..."
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
        -keyout "$CERT_DIR/privkey.pem" \
        -out "$CERT_DIR/fullchain.pem" \
        -subj "/C=US/ST=State/L=City/O=Organization/CN=$DOMAIN"

elif [ "$MODE" == "letsencrypt" ]; then
    echo "Ensuring port 80 is free for Certbot..."

    # 1. Stop the docker proxy (needs versions.env so Compose can resolve image tags).
    #    Ignored on a fresh install, where the proxy has never been started.
    cd /opt/deploy/proxy && sudo docker compose --env-file /opt/deploy/versions.env stop || true

    # 2. Stop host-based web servers that might be running
    sudo systemctl stop nginx 2>/dev/null || true
    sudo systemctl stop apache2 2>/dev/null || true

    # 3. Check port 80 again. Do not kill anything automatically: report it and stop.
    sleep 2
    PORT_80_PIDS=$(sudo lsof -t -iTCP:80 -sTCP:LISTEN 2>/dev/null || true)
    if [ -n "$PORT_80_PIDS" ]; then
        echo -e "${RED}Port 80 is still in use. Certbot needs it free.${NC}"
        echo -e "${YELLOW}Processes holding port 80:${NC}"
        sudo lsof -iTCP:80 -sTCP:LISTEN -P -n 2>/dev/null || true
        echo -e "${YELLOW}Stop the process above yourself, then run setup again. Nothing was killed.${NC}"
        exit 1
    fi

    # Certificate covers the main domain and the subdomains used in subdomain mode.
    # ftp. is not included: no service uses it, and a missing DNS record would fail the whole request.
    DOMAIN_ARGS=(-d "$DOMAIN")
    if [ "$ACCESS_MODE" == "1" ]; then
        DOMAIN_ARGS+=(-d "db.$DOMAIN" -d "n8n.$DOMAIN" -d "ap.$DOMAIN" -d "huginn.$DOMAIN")
    fi

    echo "Running Certbot for ${DOMAIN_ARGS[*]}..."
    certbot certonly --standalone "${DOMAIN_ARGS[@]}" --non-interactive --agree-tos -m "$EMAIL" --preferred-challenges http

    if [ -d "/etc/letsencrypt/live/$DOMAIN" ]; then
        cp "/etc/letsencrypt/live/$DOMAIN/privkey.pem" "$CERT_DIR/privkey.pem"
        cp "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" "$CERT_DIR/fullchain.pem"
        echo "SSL certificate obtained and copied."
    else
        echo "Error: Certbot failed. Generating fallback self-signed certificate..."
        openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
            -keyout "$CERT_DIR/privkey.pem" \
            -out "$CERT_DIR/fullchain.pem" \
            -subj "/C=US/ST=State/L=City/O=Organization/CN=$DOMAIN"
    fi
fi
