# AGENTS.md

## What this repo is

Docker images for ready-to-run datascience services (Jupyter, RStudio, VSCode, marimo…), designed in particular for [Onyxia](https://github.com/InseeFrLab/onyxia-web) based data-science platforms and published to Docker Hub as `inseefrlab/onyxia-<image>:<tag>`. Most of the "code" is Dockerfiles and bash install scripts; the Python scripts in `utils/` only orchestrate builds.

## Commands

Python tooling (Python version in `.python-version`, managed with uv). The repo is a non-packaged uv project (no `[build-system]`): uv only manages the dev tools, and the `utils/` scripts run directly with `python3`.

```bash
uv sync                                                    # install dev deps (ruff, shellcheck, hadolint)
uv run ruff check .                                        # lint Python (line-length 120, set in pyproject.toml)
uv run ruff format .                                       # format Python
uv run shellcheck --severity=warning $(git ls-files '*.sh')  # lint shell scripts
uv run hadolint $(git ls-files '*Dockerfile')              # lint Dockerfiles (config in .hadolint.yaml)
```

These same checks run on every PR in `.github/workflows/check-code-quality.yml`, and they must pass. Images are deliberately **not** built on PRs: it was tried and costs too much compute. Image builds only happen in the weekly/manual `main-workflow.yml`. As a cheaper safeguard, `utils/check_urls.py` (workflow `check-urls.yml`, run on PRs touching `versions.env` or a script, Renovate's included, and as the first job of `main-workflow.yml`, which `base` and so every build depends on) checks in seconds that every file the builds download exists, without downloading it. It finds them through the `*_URL` variables of the install scripts (see the script conventions below).

Build a full image chain locally (each layer is built with `docker build`, then tested with `container-structure-test`, which must be installed):

```bash
python3 utils/build_chain.py --chain jupyter-python --py_version 3.13.15
python3 utils/build_chain.py --chain rstudio --r_version 4.6.1
python3 utils/build_chain.py --chain jupyter-pyspark --py_version 3.13.15 --spark_version 4.2.0
# flags: --gpu (start from nvidia/cuda base), --no_test, --push
```

Local tags get a `-dev` suffix (e.g. `inseefrlab/onyxia-python-minimal:py3.13.15-dev`). `utils/build_chains.sh` builds a representative set of chains.

Test a single already-built image against one layer's tests:

```bash
container-structure-test test --image <tag> --config <layer-dir>/tests.yaml
```

There are no unit tests; image validation is entirely via each layer's `tests.yaml` (Google Container Structure Test).

## Architecture

### Layered images via `BASE_IMAGE`

Each top-level directory (`base`, `python-minimal`, `r-minimal`, `python-datascience`, `r-datascience`, `python-pytorch`, `spark`, `r-python-julia`, `jupyter`, `rstudio`, `vscode`, `marimo`) is a **build context for one layer**, not a final image. Every Dockerfile starts with `ARG BASE_IMAGE` / `FROM $BASE_IMAGE`, so the same layer is stacked onto different parents to produce different final images:

- `base` ← `ubuntu:24.04` or `nvidia/cuda:*-cudnn-devel-ubuntu24.04` (GPU variants)
- `python-minimal` / `r-minimal` ← `base`
- `python-datascience`, `python-pytorch`, `r-datascience`, `r-python-julia`, `spark` ← a minimal image
- IDE layers `jupyter`, `vscode`, `rstudio`, `marimo` ← any of the above

Because layers are reused across parents, their Dockerfiles branch on what the parent provides at build time — e.g. `if command -v julia`, or `if [[ -n "${CUDA_VERSION}" ]]` (pytorch CUDA vs CPU wheels, R CUDA config). Keep that in mind when editing a shared layer: it must still work on every parent it is stacked on.

The valid layer stacks are declared in the `chains` dict in `utils/build_chain.py` (local builds) and, independently, as the job graph in `.github/workflows/main-workflow.yml` (CI). Adding a new image means updating both.

### Script conventions inside Dockerfiles

- Every layer does `COPY --chmod=0755 scripts/ /opt/`, so `/opt` accumulates scripts from all parent layers. Child layers call helpers defined in `base/scripts/` without shipping them: `/opt/fix-user-permissions.sh`, `/opt/clean.sh`, `/opt/apt-install.sh <packages>` (installs missing apt packages, refreshing package lists if needed), and the install scripts shared by several layers (`/opt/install-python.sh` for python-minimal and r-python-julia, `/opt/install-java.sh` for r-datascience and spark). A script needed by more than one layer belongs in `base/scripts/`, not copied into each layer.
- Pattern for each layer: `USER root` → one `RUN` chaining install scripts → `/opt/fix-user-permissions.sh` → `/opt/clean.sh [extra files]` → `USER 1000`. The permission fix only chowns files not already owned by the user, to avoid duplicating files in layers.
- Downloads in build scripts must fail loudly: use `wget -nv` (never `-q`, which also hides error messages) and `curl -fsSL` (`-f` fails on HTTP errors, `-S` prints them despite `-s`). Put version lookups (`VERSION=$(curl ...)`) on their own line, and use `set -o pipefail` when they are piped, so that a failed lookup stops the build instead of producing a broken URL.
- Store the full URL of every file a script downloads in a top-level `NAME_URL="..."` variable (one per file, checksum and signature files included), and download from it. Build it only from literals, `NAME_VERSION` variables (pinned in the script, or from `versions.env`: `PYTHON_VERSION`, `R_VERSION`, `SPARK_VERSION`) and other `NAME_URL` variables: derive anything else from it, e.g. `HELM_ARCHIVE=$(basename "${HELM_URL}")`. `utils/check_urls.py` reads the `_URL` and `_VERSION` variables with one regex each, replaces each `${NAME}` (or `${NAME%.*}`, a version without its last component) with its value (once per version for `PYTHON_VERSION_1`/`_2`…) and checks each one exists. Name anything else ending in `_URL` differently (e.g. `MAVEN_REPOSITORY`, a repository root that is not a file).
- Third-party apt repositories (PostgreSQL in `base/scripts/install-system-libs.sh`, ubuntugis in `python-datascience/scripts/install-geospatial-python.sh`) are added only for the packages that need them, then removed right after, so that later installs only come from Ubuntu. Install from the repository every package whose Ubuntu counterpart would require an exact version of it (e.g. `libpq-dev` with `postgresql-client`).
- Runtime user is `onyxia` (UID 1000, group `users` GID 100) with passwordless sudo; workdir is `/home/onyxia/work`.
- Python is built from source into `/opt/python` (not the system Python); packages are installed with `uv pip install --system`. R comes from rocker scripts (`/rocker_scripts/...`), with `R_HOME=/usr/local/lib/R`.
- `base/scripts/onyxia-init.sh` is the container init script used by Onyxia at startup (region init script, Vault secrets injection, CA bundles via `PATH_TO_CA_BUNDLE`, `PIP_REPOSITORY`/`R_REPOSITORY` mirrors — see README).

### CI (`.github/workflows/`)

- `main-workflow.yml` runs weekly (Monday 01:00 UTC) and on manual dispatch. It defines one job per output image with `needs:` dependencies mirroring the layer graph, each calling the reusable `main-workflow-template.yml` with `image` (output name), `context` (layer directory), `base_image`, `languages` (`python`, `r` or `r-python`) and `spark: true` when relevant. Jobs contain no versions: `utils/generate_matrix.py` reads them from `versions.env`.
- The template runs `utils/generate_matrix.py` to expand versions × GPU/CPU into a build matrix (written to `$GITHUB_OUTPUT`), then builds, runs `<context>/tests.yaml`, and pushes only from `main`. GPU variants are built but **not tested** in CI: they are too big for GitHub-hosted runners to load and test (disk space).
- Images are built for **amd64 only**: no multi-arch build, and install scripts only download amd64 binaries. Don't add arm64 branches.
- Tag scheme: `onyxia-<image>:py<ver>` / `r<ver>` / `r<ver>-py<ver>`, plus `-spark<ver>`, `-gpu`, and a dated duplicate `-YYYY.MM.DD`. Base is `onyxia-base:latest[-gpu]`. The Docker Hub organization and image prefix are the `DH_ORGA` and `IMAGES_PREFIX` constants in `utils/generate_matrix.py`; `DH_ORGA` must stay lowercase, since Docker rejects uppercase repository names.
- Two versions of Python and R are actively maintained for users (`*_version_1` = newer, `*_version_2` = older); neither is a fallback. `r-python-julia` images only use version 1; spark images are CPU-only (`build_gpu: false`).

### Version pinning

`versions.env` (repo root) is the single source of truth for the Python, R and Spark versions and for the CUDA base image of GPU variants. It is read by the CI matrix (`utils/generate_matrix.py`, through `utils/versions.py`) and by local builds (`utils/build_chains.sh` sources it, `utils/build_chain.py` reads the CUDA image). The only copies are the `ARG` defaults of the `python-minimal`, `r-python-julia`, `r-minimal` and `spark` Dockerfiles, which CI always overrides. `renovate.json` has one regex manager per version slot (Python 1/2, R 1/2, Spark) covering `versions.env` and those Dockerfiles, and groups each slot into a single PR; version 2 only gets patch bumps, so moving it to a new minor release (e.g. when version 1 moves on) is a manual change. A separate manager tracks the CUDA image. When changing a version by hand, edit `versions.env` and the matching Dockerfile `ARG` default.

The `spark` layer installs the official Apache Spark distribution (`spark/scripts/install-spark.sh`)The only thing it adds is the S3A connector, whose jar versions are read from the distribution itself (the `hadoop-client-api` jar it ships, then the matching `hadoop-project` POM on Maven Central), so they are not pinned anywhere.

Tools downloaded at build time (kubectl, helm, AWS CLI, DuckDB CLI, quarto, git-credential-oauth, opencode, Julia, code-server, Air in RStudio images) are pinned in their install script, **not** in Dockerfiles (Dockerfiles only pin the versions the project manages: Python, R, Spark). Each script follows the same model, see `base/scripts/install-kubectl.sh`:
- a `# renovate: datasource=<datasource> depName=<name>` comment right above a `<TOOL>_VERSION="x.y.z"` line. One generic regex manager in `renovate.json` picks it up (in `scripts/*.sh` and in `.github/actions/*/action.yml`, where container-structure-test is pinned the same way), and all tool bumps land in a single weekly "Build tools" PR.
- the official release file is downloaded to a `mktemp -d` directory and verified before installing: against the upstream checksum file when there is one (kubectl, helm, quarto, git-credential-oauth, Julia, Air), against the SHA-256 GitHub records for the release asset (read from the GitHub API in the script, with `set -o pipefail`) when there is none (DuckDB, code-server), against the SHA-512 `integrity` the npm registry records for opencode (v2 is only published on npm), and with the PGP signature for the AWS CLI (the public key is embedded in `install-awscli.sh` and expires on 2027-07-01).
- amd64 only.
