# pi5 migration runbook

Moves the cluster from `anarchy-pizza` (x86) to `pi5` (Raspberry Pi 5, arm64,
Ubuntu 26.04). Written 2026-12-13. Section 1 has been run on pi5; **the later
sections have not.** Treat the first rehearsal as their test.

Order: [bootstrap](#1-bootstrap-pi5), [copy data](#3-copy-data),
[rehearse](#4-rehearse), [cut over](#5-cut-over), and if needed
[roll back](#6-roll-back). [Backups](#7-backups) are set up on pi5 once it is running.

Each command block says where it runs. "Workstation" means a bash shell on a
third computer that can `ssh anarchy-pizza` and `ssh pi5`. Merge the pi5 files
into `main` first, because Argo CD on pi5 reads `main`.

## 0. What differs on pi5

| | pi5 |
|---|---|
| Root app | `k8s/pi5/root-app.yaml`: shares `k8s/apps/`, leaves out `webui` and `vikunja-tagger` |
| Tailscale names | `argocd-pi5`, `lldap-pi5`, `tailscale-operator-pi5` |
| Certificate | No `llm.anarchy.pizza`. Synced by Argo CD, but left out until the router points at pi5 |
| Cluster data | 11 TB USB disk under `/mnt/storage/cluster`, outside the Samba share |

**Never apply `k8s/pi5/` on anarchy-pizza.** Its root app has the same name and
would prune the excluded apps there.

`k8s/pi5/manifests/header-auth-apps.yaml` and `k8s/pi5/manifests/certificate.yaml`
are copies of files in `k8s/apps/ingress/` minus the AI entries. A new route or
domain added there has to be added to the copy too.

## Objects git does not hold

Names only. All exist on anarchy-pizza today unless marked new.

### Secrets to copy

| Namespace | Secret |
|---|---|
| `authelia` | `authelia-secrets`, `authelia-identity-providers` |
| `cert-manager` | `letsencrypt-account-key` |
| `freshrss` | `freshrss-secrets` |
| `homarr` | `homarr-secrets`, `homarr-oidc-secrets` |
| `lldap` | `lldap-secrets`, `lldap-bootstrap-users` |
| `matrix` | `matrix-oidc-providers`, `matrix-oidc-secrets`, `matrix-postgres-secrets`, `matrix-redis-secrets`, `matrix-synapse-signingkey` |
| `searxng` | `searxng-secret` |
| `tailscale` | `operator-oauth` |
| `traefik` | `crowdsec-bouncer-key`, `anarchy-pizza-tls` |
| `vikunja` | `vikunja-secrets`, `vikunja-oidc-secrets`, `vikunja-postgres-secrets` |

`matrix-synapse-signingkey` looks chart-made but is not: the chart's key job is
disabled, so nothing would create it on pi5.

### ConfigMap to copy

`lldap/lldap-bootstrap-groups`

### Created new on pi5

- `argocd/homelab-docker-repo`: repository credential with its own deploy key
  (anarchy-pizza calls its one `anarchy-pizza-docker-repo`).
- `ClusterIssuer` `letsencrypt` (cluster-scoped, not a secret, not in git).

### Do not copy

Something on pi5 creates these itself. Copying the Tailscale state secrets would
make pi5 take over anarchy-pizza's tailnet identities.

- `argocd`: `argocd-secret`, `argocd-redis`, `argocd-initial-admin-secret`,
  `argocd-notifications-secret`
- `cert-manager/cert-manager-webhook-ca`
- `crowdsec/crowdsec-lapi-secrets`, `matrix/matrix-synapse`,
  `vaultwarden/vaultwarden` (rendered by their charts)
- `tailscale/operator` and `tailscale/ts-*`
- `kube-system` secrets and all `sh.helm.release.*`
- `vikunja-tagger/vikunja-tagger-secrets` (app does not run on pi5)

### Host files, not in git

- anarchy-pizza `~/update_ddns.sh`, its crontab line, and `PORKBUN_API_KEY` and
  `PORKBUN_SECRET_KEY` from `~/.env`
- anarchy-pizza Samba share `device-backups` (`/storage/nas/device-backups`,
  101 MB) and its user `sambauser`

## 1. Bootstrap pi5

Also reserve `192.168.4.113` for pi5's Wi-Fi interface in the router. If you
move to Ethernet or another address, change
`k8s/pi5/rehearsal/coredns-custom.yaml` and the commands here.

### 1.1 Host settings (on pi5)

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

The inotify values match anarchy-pizza; the stock ones crash the CrowdSec agent.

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

### 1.2 AppArmor profile for containerd (on pi5)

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

### 1.3 k3s, gated on the disk (on pi5)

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

### 1.4 Namespaces, CRDs, cert-manager, Tailscale, Argo CD (on pi5)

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
for ns in argocd cert-manager tailscale traefik authelia calibre-web crowdsec \
  dozzle freshrss homarr lldap matrix searxng uptime-kuma vaultwarden vikunja; do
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

### 1.5 Copy the secrets (workstation)

Objects go straight from one cluster to the other. Nothing is printed or written
to disk.

```bash
set -o pipefail
copy() { # kind namespace name
  ssh anarchy-pizza "kubectl --kubeconfig .kube/config get $1 -n $2 $3 -o json" |
    ssh pi5 "python3 -c 'import json,sys; o=json.load(sys.stdin); m=o[\"metadata\"]; o[\"metadata\"]={\"name\":m[\"name\"],\"namespace\":m[\"namespace\"]}; json.dump(o,sys.stdout)' |
      sudo k3s kubectl apply --server-side --force-conflicts -f -" || echo "FAILED: $1 $2/$3"
}
for s in authelia/authelia-secrets authelia/authelia-identity-providers \
  cert-manager/letsencrypt-account-key freshrss/freshrss-secrets \
  homarr/homarr-secrets homarr/homarr-oidc-secrets \
  lldap/lldap-secrets lldap/lldap-bootstrap-users \
  matrix/matrix-oidc-providers matrix/matrix-oidc-secrets \
  matrix/matrix-postgres-secrets matrix/matrix-redis-secrets \
  matrix/matrix-synapse-signingkey searxng/searxng-secret \
  tailscale/operator-oauth traefik/crowdsec-bouncer-key traefik/anarchy-pizza-tls \
  vikunja/vikunja-secrets vikunja/vikunja-oidc-secrets \
  vikunja/vikunja-postgres-secrets; do
  copy secret "${s%/*}" "${s#*/}"
done
copy configmap lldap lldap-bootstrap-groups
```

Stripping the metadata matters: a copied Argo CD tracking annotation would let
Argo CD prune the signing key.

### 1.6 Tailscale operator (on pi5)

It reads the copied `operator-oauth` secret. The hostname keeps it from colliding
with anarchy-pizza's operator.

```bash
helm install tailscale-operator tailscale-operator \
  --repo https://pkgs.tailscale.com/helmcharts --version 1.102.2 \
  -n tailscale --set operatorConfig.hostname=tailscale-operator-pi5
```

### 1.7 Repository key and root app

On the workstation, make a new read-only deploy key:

```bash
ssh-keygen -t ed25519 -N '' -C pi5-argocd -f ./pi5-deploy
gh repo deploy-key add ./pi5-deploy.pub -R acwilsondev/homelab-docker -t pi5-argocd
scp ./pi5-deploy pi5:pi5-deploy && rm ./pi5-deploy ./pi5-deploy.pub
```

On pi5. Apply the DNS override first, so no pod ever talks to anarchy-pizza's
Authelia:

```bash
cd ~
kubectl -n argocd create secret generic homelab-docker-repo \
  --from-literal=type=git \
  --from-literal=url=git@github.com:acwilsondev/homelab-docker.git \
  --from-file=sshPrivateKey=pi5-deploy
kubectl -n argocd label secret homelab-docker-repo argocd.argoproj.io/secret-type=repository
shred -u pi5-deploy

kubectl apply -f ~/homelab-docker/k8s/pi5/rehearsal/coredns-custom.yaml
kubectl -n kube-system rollout restart deploy/coredns
```

Then apply the root app **without the certificate**. A plain apply of
`root-app.yaml` creates the Certificate at the first sync; while the router does
not forward 80 and 443 to this pi5, HTTP-01 fails and counts against Let's
Encrypt limits. This adds an exclude to the applied copy only:

```bash
kubectl patch --local -f ~/homelab-docker/k8s/pi5/root-app.yaml --type=json \
  -p '[{"op":"add","path":"/spec/sources/1/directory","value":{"exclude":"certificate.yaml"}}]' \
  -o yaml | kubectl apply -f -
```

```bash
kubectl -n argocd get applications -w
kubectl -n traefik get certificate   # must show none
```

The exclude stays until a plain `kubectl apply -f` of `root-app.yaml`
([step 5.3](#53-move)). Do not run that before the router points here. If it
already does (rebuilding the live pi5), apply `root-app.yaml` as it is instead,
and skip the certificate check.

Traefik may show `Progressing`, as on anarchy-pizza: nothing gives its
`LoadBalancer` service an address.

### 1.8 Register the CrowdSec bouncer (on pi5)

Do this as soon as `crowdsec-lapi` is ready. pi5 has a fresh CrowdSec database,
and until the key is registered the bouncer blocks every request.

```bash
kubectl -n crowdsec rollout status deploy/crowdsec-lapi
kubectl -n crowdsec exec deploy/crowdsec-lapi -- cscli bouncers add traefik --key \
  "$(kubectl -n traefik get secret crowdsec-bouncer-key -o jsonpath='{.data.BOUNCER_KEY}' | base64 -d)" >/dev/null
kubectl -n crowdsec exec deploy/crowdsec-lapi -- cscli bouncers list
```

### 1.9 Check the bootstrap (on pi5)

Traefik loads the bouncer plugin from a ConfigMap as it starts, and exits if it
cannot. The pod must be `Running` and ready:

```bash
kubectl -n traefik get pods -l app.kubernetes.io/name=traefik
```

`ContainerCreating` means the root app has not created the ConfigMap yet.
`CrashLoopBackOff` means the plugin did not load: read the pod's log.

Authelia crash-looping with LDAP `Invalid Credentials` is expected until
[step 3](#3-copy-data) copies `lldap-data`. The `authelia` password in
`lldap-bootstrap-users` differs from the one in `authelia-secrets`, so
bootstrapping LLDAP is not enough. To check Authelia without the data,
bootstrap, then set that user's password from the secret (step 3 overwrites
both):

```bash
kubectl -n lldap exec deploy/lldap -- /app/bootstrap.sh
kubectl -n authelia get secret authelia-secrets \
  -o jsonpath='{.data.AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD}' | base64 -d |
  kubectl -n lldap exec -i deploy/lldap -- sh -c 'LLDAP_USER_PASSWORD="$(cat)" /app/lldap_set_password \
    --base-url http://localhost:17170 --username authelia \
    --admin-username "$LLDAP_ADMIN_USERNAME" --admin-password "$LLDAP_ADMIN_PASSWORD"'
kubectl -n authelia rollout restart deploy/authelia
```

## 2. Data that moves

| Data | How |
|---|---|
| Volumes `authelia-data`, `calibre-web-config`, `freshrss-data`, `freshrss-extensions`, `homarr-appdata`, `lldap-data`, `matrix-synapse`, `searxng-config`, `uptime-kuma-data`, `vaultwarden-data-vaultwarden-0`, `vikunja-files` | tar of the volume directory |
| `vikunja` database (12 MB), `synapse` database (19 MB) | `pg_dump` and `pg_restore`. Raw files are not safe across x86 and ARM |
| `/storage/media/books` (39 GB) | rsync |
| Not copied: `searxng-cache`, `searxng-valkey-data`, CrowdSec volumes | rebuilt |
| Not copied: `webui-data` | archive it yourself if you want the chat history |

Images with floating tags (`lldap:stable`, `uptime-kuma:2`, `authelia:4.39`,
`postgres:18`, `valkey:9-alpine`) may be newer on pi5 than on anarchy-pizza.

About 490 GB under `/storage` is not used by the cluster (Nextcloud, MinIO,
music, video and more). Copy, archive or delete it before retiring anarchy-pizza.

## 3. Copy data

Used by both the rehearsal and the cutover. anarchy-pizza's apps are down from
step 3.2 until you restart them.

### 3.1 Books (workstation, any time, apps can stay up)

Needs a running `ssh-agent` with your key, so anarchy-pizza can reach pi5.

```bash
ssh -A anarchy-pizza 'rsync -a --delete --info=progress2 /storage/media/books/ aaron@192.168.4.113:/storage/media/books/'
```

### 3.2 Stop the apps (run on anarchy-pizza, and again on pi5)

On anarchy-pizza use `export KUBECONFIG=$HOME/.kube/config`. Turn off auto-sync
on the root app **first**, or it turns the children's back on.

```bash
off='{"spec":{"syncPolicy":{"automated":null}}}'
kubectl -n argocd patch application homelab-docker --type merge -p "$off"
for a in $(kubectl -n argocd get applications -o name); do
  kubectl -n argocd patch "$a" --type merge -p "$off"
done

for d in authelia/authelia calibre-web/calibre-web freshrss/freshrss homarr/homarr \
  lldap/lldap matrix/matrix-synapse searxng/searxng uptime-kuma/uptime-kuma vikunja/vikunja; do
  kubectl -n "${d%/*}" scale deploy "${d#*/}" --replicas=0
done
kubectl -n vaultwarden scale statefulset vaultwarden --replicas=0
kubectl get pods -A   # wait until those are gone; both postgres pods stay up
```

On pi5 the apps must have synced once, so that every volume exists.

### 3.3 Export (on anarchy-pizza, needs your sudo password)

```bash
cat > ~/pi5-export.sh <<'EOF'
#!/bin/bash
set -euo pipefail
umask 077
out=/home/aaron/pi5-export
rm -rf "$out"; mkdir -p "$out"
for c in authelia_authelia-data calibre-web_calibre-web-config freshrss_freshrss-data \
  freshrss_freshrss-extensions homarr_homarr-appdata lldap_lldap-data matrix_matrix-synapse \
  searxng_searxng-config uptime-kuma_uptime-kuma-data \
  vaultwarden_vaultwarden-data-vaultwarden-0 vikunja_vikunja-files; do
  dirs=(/var/lib/rancher/k3s/storage/pvc-*_"$c")
  [ ${#dirs[@]} -eq 1 ] && [ -d "${dirs[0]}" ] || { echo "no single volume for $c"; exit 1; }
  tar -C "${dirs[0]}" --numeric-owner -cpf "$out/$c.tar" .
done
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
for db in vikunja/vikunja-postgresql matrix/matrix-postgresql; do
  kubectl -n "${db%/*}" exec "deploy/${db#*/}" -- \
    sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > "$out/${db#*/}.dump"
done
chown -R aaron:aaron "$out"
ls -l "$out"
EOF
sudo bash ~/pi5-export.sh
```

### 3.4 Transfer (workstation)

The copy is staged on pi5's USB disk, not the SD card.

```bash
set -o pipefail
ssh pi5 'd=/mnt/storage/cluster/import
  sudo rm -rf $d && sudo install -d -m 700 -o aaron -g aaron $d'
ssh anarchy-pizza 'tar -C pi5-export -cf - .' |
  ssh pi5 'umask 077; tar -C /mnt/storage/cluster/import --no-overwrite-dir -xf -'
```

### 3.5 Import (on pi5, after stopping its apps as in 3.2)

This deletes what is in pi5's volumes and databases.

```bash
cat > ~/pi5-import.sh <<'EOF'
#!/bin/bash
set -euo pipefail
[ "$(hostname)" = pi5 ] || { echo "run on pi5 only"; exit 1; }
in=/mnt/storage/cluster/import
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
for t in "$in"/*.tar; do
  c=$(basename "$t" .tar)
  dirs=(/mnt/storage/cluster/volumes/pvc-*_"$c")
  [ ${#dirs[@]} -eq 1 ] && [ -d "${dirs[0]}" ] || { echo "no single volume for $c"; exit 1; }
  find "${dirs[0]}" -mindepth 1 -delete
  tar -C "${dirs[0]}" --numeric-owner -xpf "$t"
done
for db in vikunja/vikunja-postgresql matrix/matrix-postgresql; do
  ns=${db%/*}; d=deploy/${db#*/}
  opts=''
  [ "$ns" = matrix ] && opts='-T template0 -E UTF8 --lc-collate=C --lc-ctype=C'
  kubectl -n "$ns" exec "$d" -- sh -c "dropdb -U \"\$POSTGRES_USER\" --force \"\$POSTGRES_DB\" && createdb -U \"\$POSTGRES_USER\" $opts \"\$POSTGRES_DB\""
  kubectl -n "$ns" exec -i "$d" -- \
    sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --exit-on-error' < "$in/${db#*/}.dump"
done
echo "import done"
EOF
sudo bash ~/pi5-import.sh
```

## 4. Rehearse

DNS and the router stay on anarchy-pizza throughout.

1. Do [step 3](#3-copy-data). After 3.3, bring anarchy-pizza back (workstation):

    ```bash
    ssh anarchy-pizza 'kubectl --kubeconfig .kube/config apply -f -' < k8s/argocd/root-app.yaml
    ```

    The root app restores the children's auto-sync, and they restore the
    replicas. Check that the apps answer.

2. After 3.5 and **before starting pi5's apps**, turn off the copied Uptime Kuma
   notifications (on pi5):

    ```bash
    sudo python3 - <<'EOF'
    import glob, sqlite3
    [db] = glob.glob('/mnt/storage/cluster/volumes/pvc-*_uptime-kuma_uptime-kuma-data/kuma.db')
    c = sqlite3.connect(db)
    c.execute('update notification set active = 0')
    c.commit()
    EOF
    ```

3. Start pi5's apps (on pi5), still without the certificate. The router points
   at anarchy-pizza, so do not apply `root-app.yaml` as it is
   ([step 1.7](#17-repository-key-and-root-app)). pi5 serves the copied
   `anarchy-pizza-tls` secret meanwhile.

    ```bash
    kubectl patch --local -f ~/homelab-docker/k8s/pi5/root-app.yaml --type=json \
      -p '[{"op":"add","path":"/spec/sources/1/directory","value":{"exclude":"certificate.yaml"}}]' \
      -o yaml | kubectl apply -f -
    ```

4. On one computer only, add to its hosts file:

    ```text
    192.168.4.113 auth.anarchy.pizza dozzle.anarchy.pizza uptime.anarchy.pizza search.anarchy.pizza news.anarchy.pizza library.anarchy.pizza vault.anarchy.pizza vikunja.anarchy.pizza homarr.anarchy.pizza matrix.anarchy.pizza chat.anarchy.pizza
    ```

5. Check, in a private browser window:

    - The certificate is valid on every name.
    - Authelia login, then Dozzle, Uptime Kuma, SearXNG, FreshRSS, Calibre-web.
    - OIDC sign-in on Vikunja, Homarr and Matrix (through Element).
    - Vaultwarden unlock, and opening an attachment.
    - Old data is there: tasks, messages, media, feeds, books.
    - `http://lldap-pi5:17170` and `https://argocd-pi5` over Tailscale.
    - `kubectl get pods -A` shows no restarts piling up, and `free -h` has room.
    - Reboot pi5 and check that everything returns.

    A banned address: `cscli decisions delete --ip <address>` in the
    `crowdsec-lapi` pod.

6. Remove the hosts file line. Delete `pi5-export*` on anarchy-pizza and
   `/mnt/storage/cluster/import` on pi5 (with `sudo rm -rf`): they hold
   passwords and keys.

## 5. Cut over

Plan for an outage of under an hour. Rehearse first.

The rollback window runs from here until you stop anarchy-pizza's k3s. During
it, leave anarchy-pizza's apps stopped and its auto-sync off, and do not delete
its volumes, import anything there or uninstall anything. Rollback starts those
volumes again as they were at the final copy.

### 5.1 Pause Renovate

Renovate merges minor and patch updates to `main` by itself. Stop that first:
on the workstation, open a PR that adds this as the first key of
`renovate.json`, and merge it.

```json
  "enabled": false,
```

Leave any open Renovate PR unmerged, and merge nothing else that touches
`k8s/` until the window ends. pi5 gets no updates during the window either.

### 5.2 Record the cutover commit

Wait a few minutes after that merge. On anarchy-pizza, every app must be
`Synced` at the newest commit on `main`: the root app shows it under `REV`, the
others as the second entry of `REVS`.

```bash
export KUBECONFIG=$HOME/.kube/config
kubectl -n argocd get applications -o \
  'custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,REV:.status.sync.revision,REVS:.status.sync.revisions'
```

Then, on the workstation in a clone of this repo, tag that commit and make the
rollback branch from it:

```bash
git fetch origin
git rev-parse origin/main   # must match what anarchy-pizza showed
git tag pi5-cutover origin/main
git worktree add -b rollback/pi5-cutover ../pi5-rollback pi5-cutover
cd ../pi5-rollback
sed -i 's|targetRevision: main\b|targetRevision: rollback/pi5-cutover|' \
  k8s/apps/*/application.yaml k8s/argocd/root-app.yaml
git grep -n 'targetRevision: main' -- k8s/apps k8s/argocd   # must print nothing
git commit -am 'Pin anarchy-pizza to the pi5 cutover commit'
git push origin pi5-cutover rollback/pi5-cutover
git diff --stat pi5-cutover   # 18 application.yaml files and root-app.yaml
cd -
git worktree remove ../pi5-rollback
```

The branch is needed because pinning the root app alone is not enough: every
child app reads its values from `main` by name. Do not delete the branch or the
tag during the window.

### 5.3 Move

1. Sync books (3.1).
2. Stop the apps on anarchy-pizza (3.2) and leave them stopped. Then confirm
   on the workstation that nothing reached `main` in the meantime; this must
   print nothing:

    ```bash
    git fetch origin && git diff --stat pi5-cutover origin/main -- k8s/apps k8s/argocd
    ```

    If it prints files, the tag is out of date. Start anarchy-pizza again
    ([step 4.1](#4-rehearse)), delete the tag and branch, both local and on
    GitHub, and redo 5.2.
3. Stop the apps on pi5 (3.2), then export, transfer and import (3.3 to 3.5).
   Skip the notification step, so pi5 keeps the real notifications.
4. Router: forward ports 80 and 443 to `192.168.4.113` instead of `192.168.4.25`.
   The public IP and DNS records do not change. Do this before
   starting the apps: they look up `auth.anarchy.pizza` for OIDC as they start.
5. Remove the DNS override and start pi5's apps (on pi5). This apply has no
   exclude, so Argo CD now creates the Certificate; step 4 must be done first.

    ```bash
    kubectl delete -f ~/homelab-docker/k8s/pi5/rehearsal/coredns-custom.yaml
    kubectl -n kube-system rollout restart deploy/coredns
    kubectl apply -f ~/homelab-docker/k8s/pi5/root-app.yaml
    ```

6. Watch the certificate (on pi5). cert-manager reissues it, because the copied
   one still lists `llm.anarchy.pizza`. The copy keeps serving meanwhile.

    ```bash
    kubectl -n traefik get certificate -w
    ```

7. Move DDNS. Copy `~/update_ddns.sh` to pi5, put the two `export PORKBUN_*`
   lines in `~/.env` there (`chmod 600`), and move this crontab line. Remove it
   on anarchy-pizza.

    ```text
    */10 * * * * . /home/aaron/.env && /home/aaron/update_ddns.sh >> /home/aaron/update_ddns.log 2>&1
    ```

8. From outside the LAN (phone on mobile data), repeat the checks in step 4.5.
9. In Vikunja, delete the `vikunja-tagger` webhook from each project.

### Afterwards

- Move the `device-backups` share. On pi5, copy the files to
  `/mnt/storage/device-backups`, create `sambauser`
  (`sudo useradd -M -s /usr/sbin/nologin sambauser && sudo smbpasswd -a sambauser`),
  add this to `/etc/samba/smb.conf`, and restart `smbd`:

    ```ini
    [device-backups]
      path = /mnt/storage/device-backups
      read only = no
      valid users = sambauser
      create mask = 0664
      directory mask = 0775
    ```

- Set up backups, as in [section 7](#7-backups). There are none for the app volumes until then.
- anarchy-pizza's cert-manager can no longer renew. Once you are past rollback,
  stop its k3s. That ends the rollback window.
- Then turn Renovate back on: merge a PR that removes `"enabled": false` from
  `renovate.json`. The `rollback/pi5-cutover` branch can now be deleted.

## 6. Roll back

**Data written on pi5 after the switch does not come back.** anarchy-pizza
resumes from its own volumes and databases, as they were at the final copy.
Messages, tasks, passwords and files added since then stay on pi5 only, and
these steps do not copy them. Anything you need must be exported by hand before
step 2.

anarchy-pizza runs the app versions of the cutover commit, even if `main` has
moved, because both the root app and every child read `rollback/pi5-cutover`.

1. Router: forward 80 and 443 back to `192.168.4.25`.
2. Stop pi5 (on pi5). First apply the root app without the certificate
   ([step 1.7](#17-repository-key-and-root-app)) and wait until
   `kubectl -n traefik get certificate` shows none, so that a later start of k3s
   does not attempt renewals. Then:
   `sudo systemctl disable --now k3s && sudo /usr/local/bin/k3s-killall.sh`
3. Restore anarchy-pizza from the rollback branch (workstation). Do **not**
   apply `root-app.yaml` from `main` here.

    ```bash
    git fetch origin
    git show origin/rollback/pi5-cutover:k8s/argocd/root-app.yaml |
      ssh anarchy-pizza 'kubectl --kubeconfig .kube/config apply -f -'
    ```

    This turns auto-sync back on and switches to the branch in one change. The
    root app then does the same for each child, and they restore the replicas.

4. Run the command from 5.2 again. Every app must be `Synced` at the commit
   `git rev-parse origin/rollback/pi5-cutover` prints.
5. Put the DDNS crontab line back on anarchy-pizza and remove it from pi5.
6. Check every login, and `kubectl get pods -A`. If `crowdsec-agent` is
   crash-looping, delete its pod
   ([known fault](architecture_record/2026-08-20-bring-crowdsec-under-gitops.md)).

### Back to `main` afterwards

anarchy-pizza stays on the branch until you move it, so merges to `main` do not
reach it. When ready, review what it will pick up with
`git log pi5-cutover..origin/main -- k8s/apps`, apply `k8s/argocd/root-app.yaml`
from an up-to-date `main` as in [step 4.1](#4-rehearse), and check the apps.
Only then turn Renovate back on (remove `"enabled": false`) and delete the
branch and tag.

## 7. Backups

A nightly restic backup to the same disk: 7 daily, 4 weekly and 6 monthly
restore points, deduplicated, with no app downtime. It is not managed by Argo
CD, because it needs the host disk, so install it by hand on a fresh pi5. What
it does is in [`k8s/pi5/backup/README.md`](../k8s/pi5/backup/README.md); how to
get data back is in the [restore guide](pi5-backup-restore.md).

It protects against deleted files, bad upgrades and corrupted data. It does not
protect against the disk failing: a copy elsewhere is a later step.

Install it after the apps have synced, so that the volumes exist. Take the
files from a checkout of `main` on pi5 (`git clone` or `git pull` there). Do not
copy them from a Windows checkout: its CRLF line endings make the script fail
with `No such file or directory`.

```bash
sudo apt-get install -y sqlite3 restic
mountpoint /mnt/storage   # must succeed before going on

cd k8s/pi5/backup
sudo install -m 755 pi5-backup.sh /usr/local/sbin/pi5-backup.sh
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

## 8. Off-site backup

A weekly copy of the newest backup snapshot into a restic repository in a
Google Cloud Storage bucket, so the data survives pi5, its disk or the house.
What it does is in the [backup README](../k8s/pi5/backup/README.md#off-site-copy-weekly);
getting data back, and pruning, is in the [off-site restore guide](pi5-offsite-restore.md).
Install it after section 7 works. In the commands below, replace `<bucket>`,
`<project>` and `<admin account>`. Never commit the real names or any key.

**The bucket already holds other restic repositories** (`anarchy-pizza/`,
`aaron-laptop-backup/`). They are not ours to touch: this setup only ever uses
the `pi5/` folder, and the rules below only grant access to the bucket for the
roles named, so do not run any restic command against those folders.

### 8.1 Google side (once, from a PC with an admin login)

The bucket (Coldline, public access blocked) exists. Create a service account
that can add and read objects, and delete only lock files under `pi5/locks/`:

```bash
gcloud auth login <admin account>
P=<project>; B=<bucket>
SA=pi5-offsite-backup@$P.iam.gserviceaccount.com

gcloud iam service-accounts create pi5-offsite-backup --project "$P" \
  --display-name "pi5 off-site backup (add and read only)"

gcloud storage buckets add-iam-policy-binding "gs://$B" \
  --member "serviceAccount:$SA" --role roles/storage.objectCreator
gcloud storage buckets add-iam-policy-binding "gs://$B" \
  --member "serviceAccount:$SA" --role roles/storage.objectViewer

# restic creates and deletes small lock files: allow deletes in pi5/locks/ only.
gcloud storage buckets add-iam-policy-binding "gs://$B" \
  --member "serviceAccount:$SA" --role roles/storage.objectUser \
  --condition "title=pi5-locks-only,expression=resource.name.startsWith('projects/_/buckets/$B/objects/pi5/locks/')"
```

`objectCreator` cannot overwrite or delete, `objectViewer` reads and lists, and
the conditional `objectUser` binding is the only delete right. So someone who
steals the key cannot erase the off-site copy.

### 8.2 The key, created straight onto pi5

Do not save the key on a PC or paste it into chat. From a PC with the admin
login, write it to pi5 over ssh without it touching the PC's disk:

```bash
ssh pi5 'sudo install -d -m 700 /root/.config/pi5-backup'
gcloud iam service-accounts keys create /dev/stdout --iam-account "$SA" |
  ssh pi5 'sudo sh -c "umask 077; cat > /root/.config/pi5-backup/gcs-key.json"'
ssh pi5 'sudo test -s /root/.config/pi5-backup/gcs-key.json && echo key ok'
```

### 8.3 Install on pi5

From a checkout of `main` on pi5 (not a Windows checkout, see section 7):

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

### 8.4 First run

Run it by hand instead of waiting for Sunday. **The first run uploads about
45 GiB over Wi-Fi: it takes hours.** It holds the backup lock the whole time,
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

If it fails with `error while unlocking` or a 403, the `pi5/locks/` delete rule
(8.1) is missing or its condition has a typo.

### 8.5 Rotating the key

From the admin PC: create a new key straight onto pi5 as in 8.2 (it replaces
the file), run `sudo systemctl start pi5-offsite.service` to prove it works,
then delete the old one:

```bash
gcloud iam service-accounts keys list --iam-account "$SA"
gcloud iam service-accounts keys delete <old key id> --iam-account "$SA"
```

Do this at least yearly, and at once if pi5 may have been broken into.
