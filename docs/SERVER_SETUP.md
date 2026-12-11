# Server Setup (Garage + Caddy + DuckDNS)

This guide stands up a private S3 endpoint for Medea on an **Oracle Cloud
Always Free** VM in about 20 minutes using:

- **[Garage](https://garagehq.deuxfleurs.fr/)** — a lightweight, S3-compatible
  distributed object store that runs comfortably in 1 GB of RAM.
- **[Caddy](https://caddyserver.com/)** — automatic HTTPS (Let's Encrypt) as a
  reverse proxy in front of Garage.
- **[DuckDNS](https://www.duckdns.org/)** — a free hostname pointing at the VM.

> Commands below use `fish` syntax (per this project's conventions). Every single
> command also works unmodified in `bash`; only `and`/`||` chaining would need to
> be adapted. Do **not** paste real secrets into tickets, chat, or commits.

---

## 1. Create the VM

In the Oracle Cloud console:

1. **Compute → Instances → Create instance.**
2. Image: **Ubuntu 24.04** (or 22.04).
3. Shape: **VM.Standard.E2.1.Micro** (Always Free; 1/8 OCPU, 1 GB RAM) — ample
   for a single-user media bucket.
4. Add your SSH key, create the instance, and note its **public IP**.
5. **Reserve the public IP** (Networking → Reserved public IPs) so it survives
   stop/start. A changing IP would break the DNS record and the HTTPS cert.

Log in:

```fish
ssh ubuntu@YOUR_VM_PUBLIC_IP
```

---

## 2. Open the firewall (two layers)

Oracle has a **cloud security list** *and* a host firewall; open both.

**Cloud console:** Networking → VCN → Security Lists → default →
**Add Ingress Rules** for `0.0.0.0/0` on TCP **80** and **443**
(leave **22** for SSH, ideally restricted to your IP).

**On the VM:**

```fish
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw --force enable
sudo ufw status
```

---

## 3. Install Garage

Download a release binary for `x86_64` (check the
[releases page](https://garagehq.deuxfleurs.fr/download/) for the current version
and bump the number):

```fish
curl -L https://garagehq.deuxfleurs.fr/_releases/v1.0.1/x86_64-unknown-linux-musl/garage -o /tmp/garage
sudo install -m755 /tmp/garage /usr/local/bin/garage
garage --version
```

Create a dedicated system user and data directories:

```fish
sudo useradd --system --home /var/lib/garage --shell /usr/sbin/nologin garage
sudo mkdir -p /var/lib/garage/meta /var/lib/garage/data /etc/garage
sudo chown -R garage:garage /var/lib/garage
```

---

## 4. Configure Garage

Generate two random secrets. Run each command, copy its output, and paste it into
the config below. Keep them out of shell history where possible and never commit
them.

```fish
openssl rand -hex 32
openssl rand -hex 32
```

Create `/etc/garage/garage.toml`:

```toml
metadata_dir = "/var/lib/garage/meta"
data_dir     = "/var/lib/garage/data"
db_engine    = "lmdb"

# Single node: store one copy of every object.
replication_factor = 1

rpc_bind_addr   = "[::]:3901"
rpc_public_addr = "127.0.0.1:3901"
rpc_secret      = "<PASTE_RPC_SECRET_HERE>"

[s3_api]
s3_region     = "garage"
api_bind_addr = "127.0.0.1:3900"
# Path-style keys are served at https://<domain>/<bucket>/<key>.
root_domain   = ".yourname.duckdns.org"

[s3_web]
bind_addr   = "127.0.0.1:3902"
root_domain = ".web.yourname.duckdns.org"
index       = "index.html"

[admin]
api_bind_addr = "127.0.0.1:3903"
admin_token   = "<PASTE_ADMIN_TOKEN_HERE>"
```

Notes:

- Garage binds S3 to **127.0.0.1:3900** only. Caddy (next) terminates TLS and
  proxies to it, so S3 is never exposed directly.
- `s3_region = "garage"` must match the app's **Region** field.

Install a systemd unit at `/etc/systemd/system/garage.service`:

```ini
[Unit]
Description=Garage S3 object store
After=network-online.target
Wants=network-online.target

[Service]
User=garage
Group=garage
ExecStart=/usr/local/bin/garage -c /etc/garage/garage.toml server
Restart=on-failure
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
```

Enable and start it:

```fish
sudo systemctl daemon-reload
sudo systemctl enable --now garage
sudo systemctl status garage
```

---

## 5. Initialize the cluster layout

A single-node cluster still needs one layout assignment before it accepts data.

```fish
sudo -u garage garage status
```

Copy the **node ID** (long hex string) from the output, then:

```fish
sudo -u garage garage layout assign -z dc1 -c 1G <NODE_ID>
sudo -u garage garage layout apply --version 1
```

Verify:

```fish
sudo -u garage garage status
```

---

## 6. Create the bucket and an app key

```fish
sudo -u garage garage bucket create my-site-bucket
sudo -u garage garage key create medea-app
sudo -u garage garage bucket allow --read --write my-site-bucket --key medea-app
```

The `key create` output prints the **Access Key ID** and **Secret Access Key**
once. Store them in a password manager and enter them in Medea's setup screen —
never commit them. To re-display later:

```fish
sudo -u garage garage key info medea-app
```

Confirm the bucket:

```fish
sudo -u garage garage bucket info my-site-bucket
```

---

## 7. HTTPS with Caddy

Install Caddy from its official repository:

```fish
sudo apt install -y debian-keyring debian-archive-keyring apt-transport-https curl
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | sudo gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | sudo tee /etc/apt/sources.list.d/caddy-stable.list
sudo apt update
sudo apt install -y caddy
```

Replace `/etc/caddy/Caddyfile` with:

```caddyfile
yourname.duckdns.org {
    reverse_proxy 127.0.0.1:3900
}
```

Reload Caddy (it will fetch a certificate automatically once DNS resolves):

```fish
sudo systemctl reload caddy
sudo systemctl status caddy
```

---

## 8. Point DuckDNS at the VM

1. Sign in at [duckdns.org](https://www.duckdns.org/) and create a subdomain
   (e.g. `yourname`).
2. Set its **current IP** to the VM's reserved public IP.

Because the IP is reserved, a one-time update is enough. If you skipped reserving
the IP, install `ddclient` and point it at DuckDNS so the record tracks the
instance.

Test HTTPS resolution:

```fish
curl -I https://yourname.duckdns.org
```

A `403`/`404` from S3 (rather than a TLS or connection error) means Garage and
Caddy are wired up correctly — the request just isn't signed.

---

## 9. Connect Medea

In the app's setup screen:

| Field | Value |
| --- | --- |
| Endpoint URL | `https://yourname.duckdns.org` |
| Bucket Name | `my-site-bucket` |
| Region | `garage` |
| Access Key ID | from `garage key create` |
| Secret Access Key | from `garage key create` |
| TMDB Read Token | optional, for metadata |

Press **Test Connection**, then **Save**. The first upload will create
`meta/catalog.json` automatically.

---

## Operational notes

- **Backups.** Everything is in `/var/lib/garage/{meta,data}`. Snapshot both; the
  bucket is the single source of truth.
- **Capacity.** `garage layout assign ... -c 1G` declares 1 GB of capacity for
  the node. Raise it to fit your library (for example `-c 200G`) and re-apply the
  layout. The node's declared capacity limits stored bytes, not the VM disk.
- **TLS renewal** is automatic and handled by Caddy; keep ports 80/443 reachable.
- **No public write access.** Only the `medea-app` key can read/write the bucket;
  the app uses presigned GET URLs for playback, so even those speak S3-signed
  requests.
