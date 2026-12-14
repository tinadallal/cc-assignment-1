# Assignment 1 — Containerise and deploy

**Name:** Tina Dallal
**Campus:** Segovia

## What this is

A small Flask API (`app.py`, unchanged from the starter) that greets, counts and reports
health. I packaged it as a multi-stage, non-root Docker image whose configuration comes
entirely from environment variables and whose counter lives on a named volume. I then pushed
it to Azure Container Registry and ran it on Azure Container Instances, pulling with a
managed identity and injecting the greeting as a secure environment variable.

## Build and run it locally

```bash
git clone https://github.com/tinadallal/cc-assignment-1.git && cd cc-assignment-1
docker build -t cc-demo:1.0 .
docker volume create ccdata
docker run -d --name cc-demo -p 8080:8000 -v ccdata:/data cc-demo:1.0
curl localhost:8080/ && curl localhost:8080/count && curl localhost:8080/healthz
```

Expected output (the hostname is the container ID):

```
{"greeting":"Hello from the container","hostname":"2bfa7402c645"}
{"count":1,"stored_in":"/data/counter.json"}
{"status":"ok"}
```

Show the counter surviving a container restart, and the greeting coming from outside:

```bash
curl localhost:8080/count                 # {"count":2,...}
docker rm -f cc-demo
docker run -d --name cc-demo -p 8080:8000 -v ccdata:/data \
  -e GREETING="Hola desde Segovia" cc-demo:1.0
curl localhost:8080/                      # {"greeting":"Hola desde Segovia",...}
curl localhost:8080/count                 # {"count":3,...}  - it continued
docker exec cc-demo id                    # uid=10001(appuser) - not root
```

The full run is captured in [`evidence/a-checks.txt`](evidence/a-checks.txt). The `-p 8080:8000`
chooses the host port at run time; the image only declares `EXPOSE 8000`.

**Deploying from an Apple Silicon Mac:** ACI runs `linux/amd64`, so build with
`docker build --platform linux/amd64 ...`. On my machine Docker Desktop had no amd64 emulation
(`exec format error`) and `az acr build` is blocked on student subscriptions
(`TasksOperationsNotAllowed`), so I registered QEMU once with
`docker run --privileged --rm tonistiigi/binfmt --install amd64`. The pushed image is
`linux/amd64` ([`evidence/c6-arch.txt`](evidence/c6-arch.txt)).

### Why the Dockerfile looks like this

- **Two stages.** The `builder` stage runs `pip install --prefix=/install`. The final stage
  copies only `/install`, so pip's own byproducts never reach the image. Part B1 shows what
  those byproducts are.
- **`python:3.12-slim`, pinned to a tag.** It is not `latest`, so a rebuild next month gets the same
  Python minor version.
- **User before volume.** `useradd` and `mkdir /data && chown appuser /data` happen in the same
  layer, *before* `USER appuser`. A named volume copies the ownership of the mount point from
  the image the first time it is mounted. If `/data` were root-owned, the non-root process
  could not write the counter.
- **`ENV` holds defaults only.** Every value can be overridden with `-e`; nothing is hardcoded in
  the code path.
- **Cheapest-to-change last.** `requirements.txt` → install → `app.py`. This is the order that
  makes B2 cheap.

## Configuration

| Variable | Default | What it does |
|:--|:--|:--|
| `GREETING` | `Hello from the container` | Text returned by `GET /`; proves configuration comes from outside |
| `DATA_DIR` | `/data` | Directory holding `counter.json`; mount the named volume here |
| `PORT` | `8000` | Port Flask listens on inside the container |

## Part B — layers and cache

### B1 — image size

Re-measured on 13 Dec 2026 as native `linux/arm64` builds on a clean cache. My first
measurement (in the history of this file) was taken from amd64 builds that had not been
unpacked locally. `docker history` reported **0B** for their pip layers, so those numbers could
not be attributed. The sizes below are the sums of the uncompressed layer sizes in
`docker history`. `docker image ls` reports larger totals (1.64 GB / 223 MB / 210 MB) because
with the containerd image store it adds the compressed blobs to the unpacked size. That
inflates every image and does not change the comparison.

| Build | Base | Stages | Size (sum of layers) |
|:--|:--|--:|--:|
| A — single-stage, full base | `python:3.12` | 1 | 1,231.1 MB |
| B — single-stage, slim base | `python:3.12-slim` | 1 | 175.2 MB |
| C — my `Dockerfile` | `python:3.12-slim` | 2 | 165.6 MB |

| Step | Saves | What left the image |
|:--|--:|:--|
| A → B | **1,055.9 MB** (85.8 % of A) | Debian's build toolchain and its development libraries |
| B → C | **9.6 MB** (5.5 % of B) | Bytecode that pip wrote while it ran |

Evidence: [`evidence/b1-sizes.txt`](evidence/b1-sizes.txt) (full `docker history` for all three).
The sums, differences and the pip-layer breakdown below are computed in
[`evidence/b1-attribution.txt`](evidence/b1-attribution.txt).

**A → B did roughly 110 times more work than B → C.** Both builds A and B install Flask into a
15.5 MB layer. Everything else that separates them is in the base image. The layers present
in A and absent from B are:

| A's layer | Size | What it is |
|:--|--:|:--|
| `apt-get install autoconf automake … g++ gcc imagemagick libpq-dev … make` | 693 MB | C compilers, `-dev` headers for a dozen libraries (Postgres, MySQL, ImageMagick, XML, SSL…) |
| `apt-get install git mercurial openssh-client subversion procps` | 208 MB | Version-control clients |
| `apt-get install ca-certificates curl gnupg netbase sq wget` | 63.7 MB | Download and signing tools |
| `apt-get install libbluetooth-dev tk-dev uuid-dev` | 20.5 MB | More headers, for building Python itself |
| Debian base | 156 MB vs 110 MB | The full Debian userland vs slim's minimal one (+46 MB) |
| CPython build | 74.4 MB vs 44.7 MB | Slim links with `-Wl,--strip-all`, which removes debug symbols (+29.7 MB) |

Added up: 693 + 208 + 63.7 + 20.5 + 46 + 29.7 − 5.0 (slim's own `ca-certificates`/`tzdata`
layer) ≈ 1,055.9 MB, which matches the difference. `python:3.12` is the `buildpack-deps` image:
it is built to *compile things*. This application compiles nothing, so all of that was dead
weight.

**B → C is small, and it is not the build tooling.** The slim image never had gcc in the first
place (its CPython layer purges the compilers in the same `RUN`), and Flask's dependencies
are pure-Python or ship pre-built wheels. So there is no toolchain for multi-stage to leave
behind. I extracted B's pip layer from `docker save` to see what *is* in it:

| In B's 15.5 MB pip layer (13.07 MB of files) | Size |
|:--|--:|
| Flask, Werkzeug, Jinja2, Click, MarkupSafe, itsdangerous, blinker | 4.96 MB |
| `site-packages/pip/**/__pycache__`: pip compiling **its own** modules to `.pyc` as it ran | 3.93 MB |
| `lib/python3.12/__pycache__`, `email/`, `logging/`, `http/`, `urllib/` … : stdlib modules pip imported, compiled to `.pyc` | 4.17 MB |

C's final stage copies only `/install` (5.85 MB: the packages plus their own `.pyc`). Most of
the 9.6 MB difference is the 3.93 + 4.17 MB of bytecode that running pip scattered over
`/usr/local/lib`, which stays in the builder.
pip *itself* is still in C, because it is part of the slim base layer.

**When B → C would be far larger:** when the build step needs a toolchain that the runtime
does not. Two examples:

- **Source-built dependencies.** A Python service whose dependencies have no wheel for the
  platform (`psycopg2` from source, `uwsgi`, anything on Alpine/musl) needs `gcc`,
  `build-essential` and `-dev` headers in the builder. That is about 200–700 MB, as A's
  693 MB layer shows. The runtime needs only the compiled `.so` files and the shared libraries
  they link against.
- **A compiled language.** In a Go service (`patterns/go-static` in the labs repo) the builder
  is the ~800 MB `golang` image and the final stage can be `scratch` with a ~10 MB static
  binary: a 98 % saving (typical published sizes, not measured in this assignment).

What makes the difference is the ratio of *what you need to build* to *what you need to run*.
For this app that ratio is close to 1.

### B2 — changing one line of source

I appended a comment line (`# small change`) to the end of `app.py` and rebuilt with
`docker build --progress=plain -t cc-demo:1.0 .`. From
[`evidence/b2-cache.txt`](evidence/b2-cache.txt):

```
#6 [builder 4/4] RUN pip install --no-cache-dir --prefix=/install -r requirements.txt
#6 CACHED
#7 [builder 2/4] WORKDIR /app
#7 CACHED
#8 [stage-1 3/5] RUN useradd --create-home --uid 10001 appuser  && mkdir /data  && chown appuser:appuser /data
#8 CACHED
#9 [builder 3/4] COPY requirements.txt .
#9 CACHED
#10 [stage-1 4/5] COPY --from=builder /install /usr/local
#10 CACHED
#11 [stage-1 5/5] COPY app.py .
#11 DONE 0.0s
```

Every step is `CACHED` except `#11 COPY app.py .`, the last instruction. BuildKit computes
a cache key for each step from the instruction plus the checksum of the files it reads. The
builder only ever reads `requirements.txt`, which did not change, so its whole stage is
reused, and with it `/install` and the `COPY --from=builder` layer. `useradd` reads no files
at all. `app.py` is the first input whose checksum changed. Because it is copied in the
*last* instruction, the invalidation has nothing after it to cascade into.

### B3 — making the cache worse

[`Dockerfile.b3`](Dockerfile.b3) changes one line in the builder: `COPY requirements.txt .`
becomes `COPY . .`, which copies the whole build context (including `app.py`) *before*
`pip install`. Same kind of edit (`# another change` appended to `app.py`), from
[`evidence/b3-cache.txt`](evidence/b3-cache.txt):

```
#6 [builder 2/4] WORKDIR /app
#6 CACHED
#7 [builder 3/4] COPY . .
#7 DONE 0.0s
#8 [builder 4/4] RUN pip install --no-cache-dir --prefix=/install -r requirements.txt
#8 1.057 Collecting flask==3.1.0 (from -r requirements.txt (line 1))
...
#8 1.645 Successfully installed Jinja2-3.1.6 MarkupSafe-3.0.4 Werkzeug-3.1.9 blinker-1.9.0 click-8.5.1 flask-3.1.0 itsdangerous-2.2.0
#8 DONE 1.8s
#9 [stage-1 3/5] RUN useradd ...
#9 CACHED
#10 [stage-1 4/5] COPY --from=builder /install /usr/local
#10 DONE 0.0s
#11 [stage-1 5/5] COPY app.py .
#11 DONE 0.0s
```

Side by side with B2: there, one step re-ran. Here four did. `COPY . .` now includes
`app.py`, so its checksum changes. That invalidates `pip install`, which re-downloads all
seven packages. The newly written `/install` (new `.pyc` files) then invalidates
`COPY --from=builder`. Only `useradd`, which has no file input, survives.

**The rule I broke:** copy things into the image in order of how often they change, so put
the dependency manifest before the install and the source code after it. Any instruction
that reads a frequently changing file invalidates the cache for every instruction after it.

## Part C — Azure

The `az` commands I ran, in order (resource group `rg-cc-a1-tinadallal`, France Central):

```bash
export RG=rg-cc-a1-tinadallal REGION=francecentral ACR=crcca1tinadallal

az group create -n $RG -l $REGION --tags course=cloud-computing owner=tinadallal assignment=1
az acr create -g $RG -n $ACR -l $REGION --sku Basic

# identity that may pull from the registry - no registry password anywhere
az identity create -g $RG -n id-cc-a1 -l $REGION
PRINCIPAL=$(az identity show -g $RG -n id-cc-a1 --query principalId -o tsv)
az role assignment create --assignee-object-id $PRINCIPAL \
  --assignee-principal-type ServicePrincipal --role AcrPull \
  --scope $(az acr show -n $ACR --query id -o tsv)

# build for ACI's architecture and push (az acr build is blocked on student subscriptions)
docker run --privileged --rm tonistiigi/binfmt --install amd64
docker build --platform linux/amd64 -t $ACR.azurecr.io/cc-demo:1.0 .
az acr login -n $ACR
docker push $ACR.azurecr.io/cc-demo:1.0

ID_ID=$(az identity show -g $RG -n id-cc-a1 --query id -o tsv)
az container create -g $RG -n aci-cc-a1 -l $REGION \
  --image $ACR.azurecr.io/cc-demo:1.0 --os-type Linux --cpu 1 --memory 1 \
  --ports 8000 --ip-address Public --dns-name-label cc-a1-tinadallal \
  --restart-policy OnFailure --acr-identity $ID_ID --assign-identity $ID_ID \
  --environment-variables DATA_DIR=/data PORT=8000 \
  --secure-environment-variables GREETING="Hello from ACI - Tina, Segovia (secure env var)"

curl http://cc-a1-tinadallal.francecentral.azurecontainer.io:8000/
az container show -g $RG -n aci-cc-a1 --query 'containers[0].environmentVariables'

az group delete -n $RG --yes --no-wait          # after capturing evidence/
```

**Authentication to ACR.** I used a user-assigned managed identity with only the `AcrPull` role
on this one registry. In `c2-aci.txt`, `imageRegistryCredentials` shows the identity and
`"password": null`. No credential exists that could leak into the repository, and the
registry's admin user was never enabled.

**The secure variable.** I passed `GREETING` with `--secure-environment-variables`. Through the
control plane it reads back as `"value": null` ([`evidence/c4-secure-var.txt`](evidence/c4-secure-var.txt)),
while `DATA_DIR` and `PORT` (ordinary variables) show their values. The application still
received it: `GET /` returns `"Hello from ACI - Tina, Segovia (secure env var)"`
([`evidence/c3-request.txt`](evidence/c3-request.txt)). I chose the greeting rather than a
dummy `API_KEY` because the response proves end to end that the value reached the process.

**Campus network.** On the IE network, `curl http://20.19.10.114:8000/` is answered by the
campus proxy ("Web Page Blocked", HTTP 503), not by the container. The same container answers
through its Azure DNS name, which resolves to that IP. `c3-request.txt` shows both.

**Ephemeral storage.** After `az container restart`, `/count` went from 3 back to 1
([`evidence/c5-ephemeral.txt`](evidence/c5-ephemeral.txt)). ACI has no Docker named volume,
so the counter lives in the container's writable layer and dies with it. Mounting an Azure
Files share at `/data` (Session 4) would fix that.

Evidence index: see [`evidence/README.md`](evidence/README.md).

## Before this went to production

**The web server.** `app.py` runs Flask's development server; the ACI logs say so in red.
It is single-threaded and not hardened. I would run it under `gunicorn` with a few workers
(a `CMD` change, not an app rewrite) and put HTTPS in front of it, because ACI gives a plain
HTTP public IP.

**State.** The counter is a JSON file with no locking. Two replicas, or two gunicorn workers,
would lose increments to read-modify-write races. In ACI it does not survive a restart at all.
A real counter belongs in a database (or at least an Azure Files mount, with one writer).

**Supply chain and access.** `python:3.12-slim` is pinned to a tag, but tags move. I would pin
the digest, scan the image in CI, and restrict the container's public exposure (VNet, or a
gateway) instead of a public IP on port 8000.

## AI use
I used Claude (Anthropic) through Claude Code as an assistant for this assignment. 
It helped me structure and edit the README, explained the deployment commands and helped fix errors, ran some of the commands with me,
and showed me how to inspect the B1 layer using`docker save`.
I ran the other deployment commands, collected the evidence and examined pip's layer myself.
All numbers come from my own builds and Azure deployment, and are saved in `evidence/`. I reviewed and understand every command and explanation.
A final audit/fix pass of the README and evidence consistency was done with an AI coding agent (Claude Code) on 14 Dec 2026.

## Sources

- Course labs repository, `session-04/README.md` (ACR/ACI with managed identity, secure env vars).
- Docker documentation, *Build cache* (https://docs.docker.com/build/cache/) and *Multi-stage builds* (https://docs.docker.com/build/building/multi-stage/).
- `tonistiigi/binfmt` (Docker's QEMU installer, https://github.com/tonistiigi/binfmt), used to build `linux/amd64` on Apple Silicon.
- Azure docs, secure environment variables in ACI: https://learn.microsoft.com/azure/container-instances/container-instances-environment-variables
- Azure docs, ACI pulling from ACR with a managed identity: https://learn.microsoft.com/azure/container-instances/using-azure-container-registry-mi
