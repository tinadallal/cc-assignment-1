# Evidence

Everything here is captured terminal output from my own runs, kept as text.

## Part A — the container works (local)

| File | What it holds |
|:--|:--|
| `a-checks.txt` | Clean build, all three endpoints, `docker exec id` (uid 10001), `GREETING` override, counter surviving `docker rm -f` on the named volume `ccdata`, `EXPOSE` and `User` from `docker inspect` |

## Part B — layers and cache

| File | What it holds |
|:--|:--|
| `b1-sizes.txt` | Image sizes for builds A, B and C and `docker history` for each (re-measured 13 Dec 2026, native arm64) |
| `b1-attribution.txt` | Per-image sums of the `docker history` sizes, the A→B and B→C differences, and the contents of B's pip layer extracted with `docker save` (14 Dec 2026) |
| `b2-cache.txt` | `--progress=plain` build after a one-line change to `app.py`: everything `CACHED` except `COPY app.py` |
| `b3-cache.txt` | Same change against `Dockerfile.b3` (`COPY . .` before `pip install`): pip re-runs |

## Part C — Azure (13 Dec 2026, France Central, resource group since deleted)

| File | What it holds |
|:--|:--|
| `c1-acr.txt` | `az acr repository show-tags` — `cc-demo:1.0` in `crcca1tinadallal` |
| `c2-aci.txt` | `az container show`: Running, public IP, managed-identity pull with `password: null`; container logs |
| `c3-request.txt` | `curl` to the container: all three endpoints answering, including the secure greeting |
| `c4-secure-var.txt` | `GREETING` reads `null` through the control plane |
| `c5-ephemeral.txt` | Counter back to 1 after `az container restart`: ACI storage is ephemeral |
| `c6-arch.txt` | `docker image inspect` of the pushed tag: `linux/amd64`, id matching the ACR digest in `c1-acr.txt` (14 Dec 2026) |
