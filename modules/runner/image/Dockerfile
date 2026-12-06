# The runner: OpenTofu, talosctl, kubectl and the AWS CLI, and an entrypoint
# that runs one plan, apply or tofu command against a source bundle in S3.
#
# Build for the architecture the task definition runs on:
#   docker build --platform linux/amd64 -t <repository_url>:<image_tag> .
#
# Every download is checked against a SHA-256 written here, not one fetched
# alongside it. Bump a version and its two sums together.
FROM public.ecr.aws/amazonlinux/amazonlinux:2023

ARG TARGETARCH

ARG TOFU_VERSION=1.13.11
ARG TOFU_SHA256_amd64=a1a6709a90d0e83a8ad8108df9a1aeec7e9d33127670e5a4ccbe244125a79e44
ARG TOFU_SHA256_arm64=f161e2190a1b1c743748bc73acb2a0d9f139e01334d10fbf5213ced0cf7484aa

ARG TALOSCTL_VERSION=1.14.1
ARG TALOSCTL_SHA256_amd64=7233ece94c94296a033a6ddb5efe0baf508a94c71de7e6c7b286500705924208
ARG TALOSCTL_SHA256_arm64=812406cfc3bd83a937108d5f4872a48645b96de3c01e1f3d82445e8cbd1e7a21

ARG KUBECTL_VERSION=1.37.0
ARG KUBECTL_SHA256_amd64=6129359f4e1f3848a5572ccb0b26cf28b8ca08cef38c95a765b2f64a2c961a2f
ARG KUBECTL_SHA256_arm64=922df28df248cc00a9e025f947704f1d1482de64ece54cfe57e61f19eaf1eef3

# awscli-2 for S3 and the backend's credentials; git for module sources that
# name a repository; shadow-utils only to create the user below.
RUN dnf install -y --setopt=install_weak_deps=False awscli-2 git-core tar gzip unzip shadow-utils \
 && dnf clean all \
 && rm -rf /var/cache/dnf

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN arch="${TARGETARCH:?build with BuildKit, or pass --build-arg TARGETARCH=amd64}" \
 && sha() { local v="$1_${arch}"; echo "${!v}"; } \
 && cd /tmp \
 && curl -fsSLo tofu.tar.gz "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_linux_${arch}.tar.gz" \
 && echo "$(sha TOFU_SHA256)  tofu.tar.gz" | sha256sum -c - \
 && tar -xzf tofu.tar.gz -C /usr/local/bin tofu \
 && curl -fsSLo /usr/local/bin/talosctl "https://github.com/siderolabs/talos/releases/download/v${TALOSCTL_VERSION}/talosctl-linux-${arch}" \
 && echo "$(sha TALOSCTL_SHA256)  /usr/local/bin/talosctl" | sha256sum -c - \
 && curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${arch}/kubectl" \
 && echo "$(sha KUBECTL_SHA256)  /usr/local/bin/kubectl" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/tofu /usr/local/bin/talosctl /usr/local/bin/kubectl \
 && rm -f /tmp/tofu.tar.gz \
 && tofu version && talosctl version --client --short && kubectl version --client

COPY --chmod=0755 entrypoint.sh /usr/local/bin/runner

RUN useradd --uid 10001 --create-home --shell /bin/bash runner
USER 10001
WORKDIR /home/runner
RUN mkdir -p /home/runner/.plugin-cache

ENV TF_IN_AUTOMATION=1 \
    TF_INPUT=0 \
    TF_PLUGIN_CACHE_DIR=/home/runner/.plugin-cache

ENTRYPOINT ["/usr/local/bin/runner"]
