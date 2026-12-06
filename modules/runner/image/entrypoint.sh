#!/bin/bash
# runner <mode> [args...]
#
#   plan [tofu plan args]    plan, and save the plan next to the source
#   apply                    apply the plan saved by `plan` for this run
#   run <tofu args>          any other tofu command, e.g. `run state list`
#   shell                    stay up for `aws ecs execute-command` (break-glass)
#
# Everything but shell works on s3://$RUNNER_BUCKET/runs/$RUN_ID/source.tar.gz,
# which scripts/remote.sh uploads: a root module that configures a remote
# backend. A run with local state would vanish with the task, so it is refused.
set -euo pipefail

mode="${1:-}"
[ "$#" -gt 0 ] && shift

case "$mode" in
  shell)
    echo "runner: up for ECS Exec for ${RUNNER_SHELL_SECONDS:-3600}s"
    exec sleep "${RUNNER_SHELL_SECONDS:-3600}"
    ;;
  plan | apply | run) ;;
  *)
    echo "usage: runner plan [args] | apply | run <tofu args> | shell" >&2
    exit 64
    ;;
esac

: "${RUNNER_BUCKET:?RUNNER_BUCKET is not set}"
: "${RUN_ID:?RUN_ID is not set}"
run="s3://${RUNNER_BUCKET}/runs/${RUN_ID}"

work="$(mktemp -d)"
cd "$work"
mkdir -p "$TF_PLUGIN_CACHE_DIR"

echo "runner: fetching ${run}/source.tar.gz"
aws s3 cp --only-show-errors "${run}/source.tar.gz" - | tar -xzf -

# A backend block cannot take variables, so the bucket name can live in a
# backend.hcl next to it instead, which is passed along if present.
init_args=(-input=false)
if [ -f backend.hcl ]; then
  init_args+=(-backend-config=backend.hcl)
fi
tofu init "${init_args[@]}"

# .terraform/terraform.tfstate records the initialised backend, and only exists
# for a non-local one.
backend_type=""
if [ -f .terraform/terraform.tfstate ]; then
  backend_type="$(sed -n 's/.*"type": *"\([^"]*\)".*/\1/p' .terraform/terraform.tfstate | head -n 1)"
fi
if [ -z "$backend_type" ] || [ "$backend_type" = "local" ]; then
  echo "runner: this configuration has no remote backend, so its state would be lost with the task. Configure one (an s3 backend in the runner's bucket) and run again." >&2
  exit 2
fi

case "$mode" in
  plan)
    tofu plan -input=false -out=tfplan "$@"
    aws s3 cp --only-show-errors tfplan "${run}/tfplan"
    echo "runner: plan saved; apply it with: scripts/remote.sh apply ${RUN_ID}"
    ;;
  apply)
    aws s3 cp --only-show-errors "${run}/tfplan" tfplan
    tofu apply -input=false tfplan
    ;;
  run)
    tofu "$@"
    ;;
esac
