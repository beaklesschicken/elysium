#!/usr/bin/env bash
# Makes www.elysiumhospitality.net redirect to https://elysiumhospitality.net instead of falling
# through to the server's default site (another domain's certificate, which browsers call unsafe).
#
#   ssh vps-idimmu 'mkdir -p ~/elysium-www/nginx'
#   scp deploy/add-www.sh vps-idimmu:elysium-www/
#   scp deploy/nginx/elysium-www.conf vps-idimmu:elysium-www/nginx/
#   ssh -t vps-idimmu 'sudo bash ~/elysium-www/add-www.sh'
#
# Steps: a plain-http www site first (so Let's Encrypt can check the domain), a certificate for
# www only (the shared elysiumhospitality.net certificate is left alone), then the full site with
# https. Every nginx change is tested first and undone if the test fails. Safe to run again.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SITE=elysium-www.conf
DOMAIN=www.elysiumhospitality.net
WEBROOT=/var/www/letsencrypt
AVAILABLE=/etc/nginx/sites-available/$SITE
ENABLED=/etc/nginx/sites-enabled/$SITE

step() { printf '\n==> %s\n' "$*"; }

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
[[ -f "$HERE/nginx/$SITE" ]] || { echo "nginx/$SITE must be next to this script." >&2; exit 1; }

step "Checking nginx is healthy before changing anything"
nginx -t

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Puts a site file in place and reloads nginx, or restores what was there if nginx rejects it.
install_site() {
    local had=0
    if [[ -f "$AVAILABLE" ]]; then cp -p "$AVAILABLE" "$TMP/previous"; had=1; fi
    install -m 644 "$1" "$AVAILABLE"
    ln -sfn "$AVAILABLE" "$ENABLED"
    if ! nginx -t; then
        echo "nginx rejected the new $DOMAIN site; undoing it." >&2
        if [[ $had = 1 ]]; then cp -p "$TMP/previous" "$AVAILABLE"; else rm -f "$ENABLED" "$AVAILABLE"; fi
        nginx -t && systemctl reload nginx
        exit 1
    fi
    systemctl reload nginx
}

install -d -m 755 "$WEBROOT"
if [[ ! -f /etc/letsencrypt/live/$DOMAIN/fullchain.pem ]]; then
    step "Plain-http site for $DOMAIN (for the certificate check)"
    # Just the first server block (port 80) of the site file.
    awk 'BEGIN{n=0} /^server \{/{n++} n<=1' "$HERE/nginx/$SITE" > "$TMP/http-only"
    install_site "$TMP/http-only"
    sleep 3   # let nginx's reload finish before Let's Encrypt checks
fi

step "Certificate for $DOMAIN"
certbot certonly --webroot -w "$WEBROOT" -d "$DOMAIN" --cert-name "$DOMAIN" \
    --keep-until-expiring --non-interactive

step "Full $DOMAIN site (http and https both redirect to https://elysiumhospitality.net)"
install_site "$HERE/nginx/$SITE"

step "Check"
sleep 3
for u in "https://$DOMAIN/" "http://$DOMAIN/"; do
    curl -sS -m 15 -o /dev/null -w "$u -> %{http_code} %{redirect_url}\n" "$u" || true
done
echo "Done. Renewal is automatic (certbot's timer; webroot $WEBROOT)."
