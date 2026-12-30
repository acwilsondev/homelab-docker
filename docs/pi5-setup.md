# Setting up pi5

How to build, or rebuild, the cluster host: `pi5`, a Raspberry Pi 5 (16 GB,
arm64, Ubuntu 26.04). Command blocks run on pi5 unless they say otherwise.

To recover a lost pi5: do [section 1](#1-bootstrap-pi5), then put the data back
with [section 5 of the restore guide](pi5-backup-restore.md#5-rebuilding-the-cluster).
Then set up the backups again (sections [3](#3-backups),
[4](#4-off-site-backup) and [5](#5-backup-alerts)).

This was the runbook for the move from `anarchy-pizza`, which is retired. The
move itself is in git history as `docs/pi5-migration-runbook.md`. **Restoring
the secrets from a backup (1.5) has not been tried on an empty cluster.**

Cluster data is on the 11 TB USB disk under `/mnt/storage/cluster`, outside the
Samba share.

## Objects git does not hold

### Secrets to restore

The nightly backup has all of them. [Step 1.5](#15-restore-the-secrets) puts
them back.

| Namespace | Secret |
|---|---|
| `argocd` | `homelab-docker-repo` (the repository deploy key) |
| `authelia` | `authelia-secrets`, `authelia-identity-providers` |
| `bandcampsync` | `bandcampsync-secrets` |
| `cert-manager` | `letsencrypt-account-key` |
| `freshrss` | `freshrss-secrets` |
| `lldap` | `lldap-secrets`, `lldap-bootstrap-users` |
| `matrix` | `matrix-oidc-providers`, `matrix-oidc-secrets`, `matrix-postgres-secrets`, `matrix-redis-secrets`, `matrix-synapse-signingkey` |
| `tailscale` | `operator-oauth` |
| `traefik` | `crowdsec-bouncer-key`, `anarchy-pizza-tls` |
| `vikunja` | `vikunja-secrets`, `vikunja-oidc-secrets`, `vikunja-postgres-secrets` |

`matrix-synapse-signingkey` looks chart-made but is not: the chart's key job is
disabled, so nothing would create it.

### Made by hand

- ConfigMap `lldap/lldap-bootstrap-groups` ([step 1.5](#15-restore-the-secrets))
- `ClusterIssuer` `letsencrypt` ([step 1.4](#14-namespaces-crds-cert-manager-tailscale-argo-cd))

### Do not restore

Something on the cluster creates these itself.

- `argocd`: `argocd-secret`, `argocd-redis`, `argocd-initial-admin-secret`,
  `argocd-notifications-secret`
- `cert-manager/cert-manager-webhook-ca`
- `crowdsec`: `crowdsec-lapi-secrets`, `crowdsec-ca` and the `crowdsec-*-tls`
  certificates
- `matrix/matrix-synapse`, `vaultwarden/vaultwarden` (rendered by their charts)
- `tailscale/operator` and `tailscale/ts-*`
- `kube-system` secrets and all `sh.helm.release.*`

### Host files, not in git and not in the backup

DDNS keeps the public DNS records on the current IP address: `~/update_ddns.sh`,
the two `export PORKBUN_*` lines in `~/.env` (mode 0600), and this crontab line:

```text
*/10 * * * * . /home/aaron/.env && /home/aaron/update_ddns.sh >> /home/aaron/update_ddns.log 2>&1
```

## 1. Bootstrap pi5

Also reserve `192.168.4.113` for pi5's Wi-Fi interface in the router. If you
move to Ethernet or another address, change the router's port forwards too.

### 1.1 Host settings

```bash
mountpoint /mnt/storage   # must succeed before going on

sudo install -d -m 755 /mnt/storage/cluster /mnt/storage/cluster/storage
sudo install -d -o 1000 -g 1000 /mnt/storage/cluster/storage/media/books
sudo ln -sT /mnt/storage/cluster/storage /storage

printf 'fs.inotify.max_user_instances=1024\nfs.inotify.max_user_watches=524288\n' |
  sudo tee /etc/sysctl.d/99-inotify.conf
sudo sysctl --system

sudo fallocate -l 4G /mnt/storage/cluster/swapfile
sudo chmod 600 /mnt/storage/cluster/swapfile
sudo mkswap /mnt/storage/cluster/swapfile
echo '/mnt/storage/cluster/swapfile none swap sw,nofail,x-systemd.requires-mounts-for=/mnt/storage 0 0' |
  sudo tee -a /etc/fstab
sudo swapon /mnt/storage/cluster/swapfile
```

The stock inotify values crash the CrowdSec agent.

pi5 is on Wi-Fi, so turn power saving off, now and at every boot:

```bash
sudo apt-get install -y iw
sudo tee /etc/systemd/system/wifi-powersave-off.service <<'UNIT'
[Unit]
Description=Turn off Wi-Fi power saving on wlan0
BindsTo=sys-subsystem-net-devices-wlan0.device
After=sys-subsystem-net-devices-wlan0.device

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/iw dev wlan0 set power_save off

[Install]
WantedBy=sys-subsystem-net-devices-wlan0.device
UNIT
sudo systemctl daemon-reload
sudo systemctl enable --now wifi-powersave-off
iw dev wlan0 get power_save   # Power save: off
```

### 1.2 AppArmor profile for containerd

Ubuntu 26.04 makes containerd's default profile refuse signals between
containers: Postgres never starts (`gosu` spins) and
`journalctl -k | grep 'DENIED.*signal'` shows denials. Load the fixed profile
before k3s first starts:

```bash
git clone https://github.com/acwilsondev/homelab-docker.git ~/homelab-docker
sudo install -m 644 ~/homelab-docker/k8s/pi5/host/cri-containerd.apparmor.d /etc/apparmor.d/
sudo apparmor_parser -Kr /etc/apparmor.d/cri-containerd.apparmor.d
```

Once k3s ships a containerd with
[containerd/containerd#14487](https://github.com/containerd/containerd/pull/14487),
delete `/etc/apparmor.d/cri-containerd.apparmor.d` and reboot. v1.36.3+k3s1 does
not have it.

### 1.3 k3s, gated on the disk

Write the gate before installing, so k3s never starts without it. The
`config.yaml` makes later `kubectl` and `sudo k3s kubectl` calls use the data
directory on the disk; without it they unpack k3s onto the SD card.

```bash
sudo mkdir -p /etc/systemd/system/k3s.service.d
printf '[Unit]\nRequiresMountsFor=/mnt/storage\nAssertPathIsMountPoint=/mnt/storage\n' |
  sudo tee /etc/systemd/system/k3s.service.d/10-require-storage.conf

sudo mkdir -p /etc/rancher/k3s
echo 'data-dir: /mnt/storage/cluster/k3s' | sudo tee /etc/rancher/k3s/config.yaml

curl -sfL https://get.k3s.io |
  INSTALL_K3S_VERSION='v1.36.3+k3s1' INSTALL_K3S_SKIP_START=true sh -s - server \
    --disable traefik \
    --disable servicelb \
    --default-local-storage-path /mnt/storage/cluster/volumes

sudo systemctl daemon-reload
sudo systemctl start k3s

mkdir -p ~/.kube
sudo cat /etc/rancher/k3s/k3s.yaml > ~/.kube/config
chmod 600 ~/.kube/config
echo 'export KUBECONFIG=$HOME/.kube/config' >> ~/.bashrc
export KUBECONFIG=$HOME/.kube/config
kubectl get nodes
```

Check the gate once, while the cluster is still empty: run `sudo poweroff`,
unplug the USB disk, and boot. `systemctl is-active k3s` must not say `active`.
Plug the disk back in and reboot.

The disk is mounted with `nofail` and a 15 s device timeout. If it is slow to
appear at boot, k3s stays down until `sudo systemctl start k3s`.

### 1.4 Namespaces, CRDs, cert-manager, Tailscale, Argo CD

The root app holds Traefik objects for many namespaces. On an empty cluster its
first sync fails without the namespaces and CRDs, so create both first.

Install Helm from a release tarball and check its checksum:

```bash
cd ~ && V=v3.19.0
curl -fsSLO https://get.helm.sh/helm-$V-linux-arm64.tar.gz
curl -fsSL https://get.helm.sh/helm-$V-linux-arm64.tar.gz.sha256sum | sha256sum -c -
tar -xzf helm-$V-linux-arm64.tar.gz linux-arm64/helm
sudo install linux-arm64/helm /usr/local/bin/helm
```

```bash
for ns in argocd cert-manager tailscale traefik authelia bandcampsync calibre-web \
  crowdsec dozzle freshrss lldap matrix navidrome pinry uptime-kuma vaultwarden vikunja; do
  kubectl create namespace "$ns"
done

# Version must match k8s/apps/traefik/application.yaml
helm show crds traefik --repo https://traefik.github.io/charts --version 41.7.1 |
  kubectl apply --server-side -f -

helm install cert-manager cert-manager --repo https://charts.jetstack.io \
  --version v1.21.1 -n cert-manager --set crds.enabled=true --wait

kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.5.1/manifests/install.yaml
```

```bash
kubectl apply -f - <<'EOF'
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: YOUR-ACME-EMAIL   # replace
    privateKeySecretRef:
      name: letsencrypt-account-key
    solvers:
      - http01:
          ingress:
            ingressClassName: traefik
EOF
```

### 1.5 Restore the secrets

If `/mnt/storage` survived, last night's copy is in the staging folder. If not,
restore `/mnt/storage/backups/staging` first ([off-site guide](pi5-offsite-restore.md#2-a-few-files))
and point `s` at the restored file. Needs `jq`. Only names are printed.

```bash
s=/mnt/storage/backups/staging/kubernetes/secrets.json
sudo cat "$s" | jq '
  ["argocd/homelab-docker-repo",
   "authelia/authelia-secrets", "authelia/authelia-identity-providers",
   "bandcampsync/bandcampsync-secrets",
   "cert-manager/letsencrypt-account-key", "freshrss/freshrss-secrets",
   "lldap/lldap-secrets", "lldap/lldap-bootstrap-users",
   "matrix/matrix-oidc-providers", "matrix/matrix-oidc-secrets",
   "matrix/matrix-postgres-secrets", "matrix/matrix-redis-secrets",
   "matrix/matrix-synapse-signingkey", "tailscale/operator-oauth",
   "traefik/crowdsec-bouncer-key", "traefik/anarchy-pizza-tls",
   "vikunja/vikunja-secrets", "vikunja/vikunja-oidc-secrets",
   "vikunja/vikunja-postgres-secrets"] as $want
  | {apiVersion: "v1", kind: "List", items: [.items[]
      | select("\(.metadata.namespace)/\(.metadata.name)" | IN($want[]))
      | .metadata |= {name, namespace, labels}]}' |
  kubectl apply --server-side --force-conflicts -f -   # 19 secrets

kubectl -n lldap create configmap lldap-bootstrap-groups \
  --from-literal=admins.json='{"name": "admins"}' \
  --from-literal=users.json='{"name": "users"}'
```

Stripping the annotations matters: a restored Argo CD tracking annotation would
let Argo CD prune the signing key.

### 1.6 Tailscale operator

It reads the restored `operator-oauth` secret. On a rebuild, first delete the old
`tailscale-operator-pi5`, `argocd-pi5` and `lldap-pi5` machines in the Tailscale
admin console, or the new ones get other names.

```bash
helm install tailscale-operator tailscale-operator \
  --repo https://pkgs.tailscale.com/helmcharts --version 1.102.2 \
  -n tailscale --set operatorConfig.hostname=tailscale-operator-pi5
```

### 1.7 Root app

**The router must forward ports 80 and 443 to this pi5 first.** The root app
creates the Certificate at its first sync. If the ports do not reach pi5, HTTP-01
fails and counts against Let's Encrypt limits.

```bash
kubectl apply -f ~/homelab-docker/k8s/pi5/root-app.yaml
kubectl -n argocd get applications -w
kubectl -n traefik get certificate   # READY becomes True
```

Traefik may show `Progressing`: nothing gives its `LoadBalancer` service an
address.

If the deploy key is lost, make a new read-only one on a workstation, copy it to
pi5, and create the secret from it:

```bash
# workstation
ssh-keygen -t ed25519 -N '' -C pi5-argocd -f ./pi5-deploy
gh repo deploy-key add ./pi5-deploy.pub -R acwilsondev/homelab-docker -t pi5-argocd
scp ./pi5-deploy pi5:pi5-deploy && rm ./pi5-deploy ./pi5-deploy.pub

# pi5
kubectl -n argocd create secret generic homelab-docker-repo \
  --from-literal=type=git \
  --from-literal=url=git@github.com:acwilsondev/homelab-docker.git \
  --from-file=sshPrivateKey=pi5-deploy
kubectl -n argocd label secret homelab-docker-repo argocd.argoproj.io/secret-type=repository
shred -u pi5-deploy
```

### 1.8 Register the CrowdSec bouncer

Do this as soon as `crowdsec-lapi` is ready. A new cluster has an empty CrowdSec
database, and until the key is registered the bouncer blocks every request.

```bash
kubectl -n crowdsec rollout status deploy/crowdsec-lapi
kubectl -n crowdsec exec deploy/crowdsec-lapi -- cscli bouncers add traefik --key \
  "$(kubectl -n traefik get secret crowdsec-bouncer-key -o jsonpath='{.data.BOUNCER_KEY}' | base64 -d)" >/dev/null
kubectl -n crowdsec exec deploy/crowdsec-lapi -- cscli bouncers list
```

### 1.9 Check the bootstrap

Traefik loads the bouncer plugin from a ConfigMap as it starts, and exits if it
cannot. The pod must be `Running` and ready:

```bash
kubectl -n traefik get pods -l app.kubernetes.io/name=traefik
```

`ContainerCreating` means the root app has not created the ConfigMap yet.
`CrashLoopBackOff` means the plugin did not load: read the pod's log.

Authelia crash-looping with LDAP `Invalid Credentials` is expected until
[the restore](pi5-backup-restore.md#5-rebuilding-the-cluster) brings back `lldap-data`. The `authelia` password in
`lldap-bootstrap-users` differs from the one in `authelia-secrets`, so
bootstrapping LLDAP is not enough. To check Authelia without the data,
bootstrap, then set that user's password from the secret (the restore
overwrites both):

```bash
kubectl -n lldap exec deploy/lldap -- /app/bootstrap.sh
kubectl -n authelia get secret authelia-secrets \
  -o jsonpath='{.data.AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD}' | base64 -d |
  kubectl -n lldap exec -i deploy/lldap -- sh -c 'LLDAP_USER_PASSWORD="$(cat)" /app/lldap_set_password \
    --base-url http://localhost:17170 --username authelia \
    --admin-username "$LLDAP_ADMIN_USERNAME" --admin-password "$LLDAP_ADMIN_PASSWORD"'
kubectl -n authelia rollout restart deploy/authelia
```

## 2. Stop the apps

Do this before restoring data. Turn off auto-sync on the root app **first**, or
it turns the children's back on. The apps must have synced once, so that every
volume exists.

```bash
off='{"spec":{"syncPolicy":{"automated":null}}}'
kubectl -n argocd patch application homelab-docker --type merge -p "$off"
for a in $(kubectl -n argocd get applications -o name); do
  kubectl -n argocd patch "$a" --type merge -p "$off"
done

for d in authelia/authelia calibre-web/calibre-web freshrss/freshrss \
  lldap/lldap matrix/matrix-synapse navidrome/navidrome pinry/pinry \
  uptime-kuma/uptime-kuma vikunja/vikunja; do
  kubectl -n "${d%/*}" scale deploy "${d#*/}" --replicas=0
done
kubectl -n vaultwarden scale statefulset vaultwarden --replicas=0
kubectl get pods -A   # wait until those are gone; both postgres pods stay up
```

To start them again, apply the root app. It resets each child's sync policy and
replicas:

```bash
kubectl apply -f ~/homelab-docker/k8s/pi5/root-app.yaml
```

## 3. Backups

A nightly restic backup to the same disk: 7 daily, 4 weekly and 6 monthly
restore points, deduplicated, with no app downtime. It is not managed by Argo
CD, because it needs the host disk, so install it by hand on a fresh pi5. What
it does is in [`k8s/pi5/backup/README.md`](../k8s/pi5/backup/README.md); how to
get data back is in the [restore guide](pi5-backup-restore.md).

It protects against deleted files, bad upgrades and corrupted data. It does not
protect against the disk failing: that is what [section 4](#4-off-site-backup) is
for.

Install it after the apps have synced, so that the volumes exist. Take the
files from a checkout of `main` on pi5 (`git clone` or `git pull` there). Do not
copy them from a Windows checkout: its CRLF line endings make the script fail
with `No such file or directory`.

```bash
sudo apt-get install -y sqlite3 restic jq
mountpoint /mnt/storage   # must succeed before going on

cd k8s/pi5/backup
sudo install -m 755 pi5-backup.sh pi5-kuma-push.sh /usr/local/sbin/
sudo install -m 644 pi5-backup.service pi5-backup.timer \
  pi5-backup-check.service pi5-backup-check.timer /etc/systemd/system/

# The repository password. Made once; an existing file is kept.
sudo sh -c 'umask 077; [ -s /root/.restic-password ] || openssl rand -base64 32 > /root/.restic-password'
sudo chmod 600 /root/.restic-password

sudo systemctl daemon-reload
sudo systemctl enable --now pi5-backup.timer pi5-backup-check.timer
systemctl list-timers 'pi5-backup*'
```

**Now copy the password into your password manager**
(`sudo cat /root/.restic-password`). It is the only key to the backups, and it
sits on the same disk as them. On a rebuilt pi5, put the saved password back in
that file instead of generating a new one, or the existing repository cannot be
opened.

Run the first backup now rather than waiting for 03:00. It copies about 50 GB
and takes a while (an hour or more on a USB disk), and the apps stay up:

```bash
sudo systemctl start --no-block pi5-backup.service
journalctl -fu pi5-backup.service     # Ctrl-C leaves it running
```

It ends with `pi5-backup: done`. The nightly runs only read what changed.
Then check it:

```bash
sudo cat /mnt/storage/backups/last-success
sudo -i env RESTIC_REPOSITORY=/mnt/storage/backups/restic RESTIC_PASSWORD_FILE=/root/.restic-password \
  RESTIC_CACHE_DIR=/mnt/storage/backups/cache restic snapshots
```

Then try a restore into a scratch folder ([restore guide](pi5-backup-restore.md))
before you rely on it.

## 4. Off-site backup

A nightly copy of the backup snapshots into a restic repository in a Google
Cloud Storage bucket, with the same retention, so the data survives pi5, its disk or the house.
What it does is in the [backup README](../k8s/pi5/backup/README.md#off-site-copy-nightly);
getting data back is in the [off-site restore guide](pi5-offsite-restore.md).
Install it after section 3 works. In the commands below, replace `<bucket>`,
`<project>` and `<admin account>`. Never commit the real names or any key.

**The bucket already holds other restic repositories** (`anarchy-pizza/`,
`aaron-laptop-backup/`). They are not ours to touch: this setup only ever uses
the `pi5/` folder, and the rules below only grant access to the bucket for the
roles named, so do not run any restic command against those folders.

### 4.1 Google side (once, from a PC with an admin login)

The bucket (Coldline, public access blocked) exists. Create a service account
that can add and read objects, and delete only under `pi5/`:

```bash
gcloud auth login <admin account>
P=<project>; B=<bucket>
SA=pi5-offsite-backup@$P.iam.gserviceaccount.com

gcloud iam service-accounts create pi5-offsite-backup --project "$P" \
  --display-name "pi5 off-site backup"

gcloud storage buckets add-iam-policy-binding "gs://$B" \
  --member "serviceAccount:$SA" --role roles/storage.objectCreator
gcloud storage buckets add-iam-policy-binding "gs://$B" \
  --member "serviceAccount:$SA" --role roles/storage.objectViewer

# Pruning and restic's lock files need deletes: allow them in pi5/ only.
gcloud storage buckets add-iam-policy-binding "gs://$B" \
  --member "serviceAccount:$SA" --role roles/storage.objectUser \
  --condition "title=pi5-folder-only,expression=resource.name.startsWith('projects/_/buckets/$B/objects/pi5/')"
```

The conditional `objectUser` binding is the only delete right. Someone who steals
the key can delete the off-site copy, but the bucket's soft delete keeps deleted
objects for 7 days. Check that it is on:

```bash
gcloud storage buckets describe "gs://$B" --format='value(soft_delete_policy)'
```

### 4.2 The key, created straight onto pi5

Do not save the key on a PC or paste it into chat. From a PC with the admin
login, write it to pi5 over ssh without it touching the PC's disk:

```bash
ssh pi5 'sudo install -d -m 700 /root/.config/pi5-backup'
gcloud iam service-accounts keys create /dev/stdout --iam-account "$SA" |
  ssh pi5 'sudo sh -c "umask 077; cat > /root/.config/pi5-backup/gcs-key.json"'
ssh pi5 'sudo test -s /root/.config/pi5-backup/gcs-key.json && echo key ok'
```

### 4.3 Install on pi5

From a checkout of `main` on pi5 (not a Windows checkout, see section 3):

```bash
sudo install -d -m 755 /etc/pi5-backup
sudo sh -c 'umask 077; cat > /etc/pi5-backup/offsite.env' <<'ENV'
OFFSITE_BUCKET=<bucket>
OFFSITE_PROJECT=<project>
# OFFSITE_PREFIX=pi5
# OFFSITE_LIMIT_KIBS=3000
ENV

cd k8s/pi5/backup
sudo install -m 755 pi5-offsite.sh /usr/local/sbin/pi5-offsite.sh
sudo install -m 644 pi5-offsite.service pi5-offsite.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now pi5-offsite.timer
systemctl list-timers 'pi5-offsite*'
```

`OFFSITE_LIMIT_KIBS` is the upload cap in KiB per second (3000 is about
24 Mbit/s).

### 4.4 First run

Run it by hand instead of waiting for the night. **The first run uploads about
140 GiB over Wi-Fi: about 14 hours at the default limit.** It holds the backup lock the whole time,
so start it in the morning, after a backup has finished, and expect that
night's backup to be skipped if it is still running.

```bash
sudo systemctl start --no-block pi5-offsite.service
journalctl -fu pi5-offsite.service     # Ctrl-C leaves it running
```

It ends with `pi5-offsite: done`. Then check, and restore a few files from the
bucket ([off-site restore guide](pi5-offsite-restore.md#2-a-few-files)) before
relying on it:

```bash
sudo cat /mnt/storage/backups/offsite-last-success
```

If it fails with `error while unlocking` or a 403, the `pi5/` delete rule (4.1)
is missing or its condition has a typo.

### 4.5 Rotating the key

From the admin PC: create a new key straight onto pi5 as in 4.2 (it replaces
the file), run `sudo systemctl start pi5-offsite.service` to prove it works,
then delete the old one:

```bash
gcloud iam service-accounts keys list --iam-account "$SA"
gcloud iam service-accounts keys delete <old key id> --iam-account "$SA"
```

Do this at least yearly, and at once if pi5 may have been broken into.

## 5. Backup alerts

Each backup job reports how it ended to its own push monitor in Uptime Kuma
(`pi5-kuma-push.sh`, installed in section 3). A monitor goes down when its job
fails, or when it hears nothing for its heartbeat interval.

In Uptime Kuma, add three monitors of type **Push**, with 0 retries:

| Monitor | Heartbeat interval | Variable |
|---|---|---|
| Backup - Nightly | 93600 s (26 h) | `KUMA_TOKEN_BACKUP` |
| Backup - Off-site | 100800 s (28 h) | `KUMA_TOKEN_OFFSITE` |
| Backup - Weekly check | 691200 s (8 days) | `KUMA_TOKEN_CHECK` |

Each one shows a push URL. Put the token, the part between `/api/push/` and
`?`, in `/etc/pi5-backup/kuma.env`:

```bash
sudo sh -c 'umask 077; cat > /etc/pi5-backup/kuma.env' <<'ENV'
KUMA_TOKEN_BACKUP=<token>
KUMA_TOKEN_OFFSITE=<token>
KUMA_TOKEN_CHECK=<token>
ENV
```

The monitors are only useful with a notification set up in Uptime Kuma
(Settings, Notifications) and turned on for them. To test one, send a failure
and then a success:

```bash
sudo SERVICE_RESULT=test /usr/local/sbin/pi5-kuma-push.sh pi5-backup.service
sudo SERVICE_RESULT=success /usr/local/sbin/pi5-kuma-push.sh pi5-backup.service
```

Uptime Kuma runs on pi5, so it cannot report that pi5 itself is down.

## 6. Bandcamp downloads

A nightly CronJob (`k8s/apps/bandcampsync/`) runs at 06:00 Denver time and puts
new Bandcamp purchases, as 320 kbps MP3s, in
`/mnt/storage/share/music/Bandcamp`, which Navidrome reads. It never writes in
`music/Library`.

**It downloads nothing until `/config/ignores.txt` on its volume names at least
one item.** That list holds the ids of what you already have, and each download
adds to it.

### 6.1 Before the app first syncs

The folder, owned by the Samba group `sambanas` (gid 983) that the job runs as:

```bash
sudo mkdir -p /mnt/storage/share/music/Bandcamp
sudo chgrp sambanas /mnt/storage/share/music/Bandcamp
sudo chmod 2775 /mnt/storage/share/music/Bandcamp
getent group sambanas   # must show gid 983
```

In Uptime Kuma, add a monitor of type **Push** named `Bandcamp sync`, heartbeat
interval 93600 s (26 h), 0 retries. Its token is the part of the push URL
between `/api/push/` and `?`.

Get the cookie: log in to bandcamp.com in a browser, then export its cookies to
`cookies.txt` (Netscape format), or copy the value of the page's `Cookie` request
header from the developer tools into that file. **It gives full access to the
account.** Copy it to pi5 (`scp cookies.txt pi5:cookies.txt`) and delete the
local file. Then, on pi5:

```bash
kubectl get namespace bandcampsync || kubectl create namespace bandcampsync
read -rsp 'Kuma push token: ' t; echo
kubectl -n bandcampsync create secret generic bandcampsync-secrets \
  --from-file=cookies.txt="$HOME/cookies.txt" \
  --from-file=KUMA_TOKEN=<(printf %s "$t")
unset t; shred -u ~/cookies.txt
```

### 6.2 First run

After Argo CD has synced, `kubectl -n bandcampsync get cronjob` shows the job.
The app stays `Progressing` until the first pod creates the volume. A nightly
run before the list exists refuses and turns the monitor down.

The jobs below are started by hand, and Kubernetes does not stop them from
overlapping the nightly one. Do not start or leave one running across 06:00
Denver time: two runs would overwrite each other's `ignores.txt`.

**Dry run.** It lists what would be downloaded, with ids, and changes nothing:

```bash
kubectl -n bandcampsync create job dry-run --from=cronjob/bandcampsync \
    --dry-run=client -o yaml |
  kubectl set env --local -f - DRY_RUN=1 -o yaml |
  kubectl -n bandcampsync apply -f -
# If this times out, the job failed: the log says why.
kubectl -n bandcampsync wait --for=condition=complete job/dry-run --timeout=30m
kubectl -n bandcampsync logs job/dry-run > ~/bandcamp-dry-run.log
grep 'DRY RUN: would download' ~/bandcamp-dry-run.log
```

**The skip list.** Match that list against the artist, album and title tags of
the music you already have, and count your local tracks for each match, so that
an album you only partly have is not skipped without you noticing. Check the
result yourself. Then write `ignores.txt`, one item per line:

```text
1234567890  # Artist / Album
```

Put it on the volume:

```bash
dir=$(kubectl get pv -o jsonpath='{range .items[?(@.spec.claimRef.namespace=="bandcampsync")]}{.spec.hostPath.path}{.spec.local.path}{end}')
echo "$dir"   # must not be empty
sudo install -o 999 -g 983 -m 664 ignores.txt "$dir/ignores.txt"
```

**Test with the newest missing purchase.** `UNTIL_DATE` stops at purchases made
before that day (GMT). Take the date from your Bandcamp purchases page:

```bash
kubectl -n bandcampsync create job test-run --from=cronjob/bandcampsync \
    --dry-run=client -o yaml |
  kubectl set env --local -f - UNTIL_DATE=YYYY-MM-DD -o yaml |   # replace
  kubectl -n bandcampsync apply -f -
kubectl -n bandcampsync wait --for=condition=ready pod -l job-name=test-run
kubectl -n bandcampsync logs -f job/test-run
find /mnt/storage/share/music/Bandcamp -name '*.mp3' -exec stat -c '%u:%g %a %n' {} +
find /mnt/storage/share/music/Bandcamp -name '*.mp3' -exec file {} +
```

The files must be `999:983`, `664` and 320 kbps, show up in Navidrome, and the
monitor must be up.

**Full run.** Note the size of the library first, and check afterwards that it
is unchanged:

```bash
find /mnt/storage/share/music/Library -type f -printf '%s\n' | awk '{n++; s+=$1} END {print n, s}'
kubectl -n bandcampsync create job full-run --from=cronjob/bandcampsync
kubectl -n bandcampsync wait --for=condition=ready pod -l job-name=full-run
kubectl -n bandcampsync logs -f job/full-run
```

A run stops after 12 hours. What it finished stays on the list, so the next run
carries on. Then delete the jobs:

```bash
kubectl -n bandcampsync delete job dry-run test-run full-run --ignore-not-found
```

### 6.3 Day to day

The monitor goes down when the job fails: an expired cookie, an album that did
not download, or no run at all. The log of the last failed job says which:

```bash
kubectl -n bandcampsync get jobs
kubectl -n bandcampsync logs job/<name>
```

**Replacing an expired cookie.** Make a new `cookies.txt` as in 6.1, copy it to
pi5, then:

```bash
printf '{"data":{"cookies.txt":"%s"}}' "$(base64 -w0 < ~/cookies.txt)" |
  kubectl -n bandcampsync patch secret bandcampsync-secrets --type merge --patch-file /dev/stdin
shred -u ~/cookies.txt
kubectl -n bandcampsync create job check --from=cronjob/bandcampsync
```

**Downloading something again.** Remove its line from `ignores.txt`, delete its
folder, and delete `.bandcampsync-state.json` in the Bandcamp folder, which
records how far into the collection the last run looked.

**After rebuilding the cluster.** The volume is only created when a pod first
uses it, so do a dry run before restoring volumes, or write `ignores.txt` from
the restored copy by hand.
