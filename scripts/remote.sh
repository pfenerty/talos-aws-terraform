#!/usr/bin/env bash
# Run OpenTofu in the runner built by modules/runner: inside the cluster's VPC,
# for clusters whose APIs are private. Run it from the root module's directory.
#
#   remote.sh plan [tofu plan args]   upload this directory, plan, save the plan
#   remote.sh apply <run-id>          apply the plan a plan run saved
#   remote.sh run <tofu args>         upload this directory, run any tofu command
#                                     (run state list, run output cluster_endpoint)
#   remote.sh shell                   break-glass shell inside the VPC, with
#                                     talosctl and kubectl, over ECS Exec
#
# Everything a task prints is kept in CloudWatch Logs, so never print a secret
# with it: no `run output -raw kubeconfig`.
#
# Settings come from .runner.env in this directory, or the file $RUNNER_ENV
# names: `terraform output -raw runner_env > .runner.env` in the runner's own
# configuration. AWS credentials come from the environment as usual.
#
# Needs the AWS CLI v2, and the Session Manager plugin for `shell`. Written for
# bash 3.2 and BSD tools as well as GNU.
set -euo pipefail

die() {
  echo "remote.sh: $*" >&2
  exit 1
}

usage() {
  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
  exit 64
}

[ "$#" -gt 0 ] || usage
mode="$1"
shift
case "$mode" in -h | --help | help) usage ;; esac

env_file="${RUNNER_ENV:-.runner.env}"
[ -f "$env_file" ] || die "no $env_file here. Write it with: terraform output -raw runner_env > .runner.env"

# Only the KEY=VALUE lines the module writes; nothing is executed.
while IFS='=' read -r key value; do
  case "$key" in
    RUNNER_REGION | RUNNER_CLUSTER | RUNNER_TASK_DEFINITION | RUNNER_SUBNETS | RUNNER_SECURITY_GROUP | RUNNER_BUCKET | RUNNER_LOG_GROUP)
      printf -v "$key" '%s' "$value"
      ;;
  esac
done < "$env_file"

for key in RUNNER_REGION RUNNER_CLUSTER RUNNER_TASK_DEFINITION RUNNER_SUBNETS RUNNER_SECURITY_GROUP RUNNER_BUCKET RUNNER_LOG_GROUP; do
  [ -n "${!key:-}" ] || die "$env_file does not set $key"
done

export AWS_REGION="$RUNNER_REGION"
export AWS_PAGER=""

json_string() {
  printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
}

new_run_id() {
  printf '%s-%s' "$(date -u +%Y%m%dT%H%M%SZ)" "$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
}

# The working directory as it stands, minus what belongs to this machine:
# provider caches, local state and plan files, and these settings.
upload_source() {
  echo "remote.sh: uploading $(pwd) as run $1"
  tar -czf - \
    --exclude ./.terraform \
    --exclude '*.tfstate' \
    --exclude '*.tfstate.*' \
    --exclude ./.runner.env \
    --exclude ./tfplan \
    . | aws s3 cp --only-show-errors - "s3://${RUNNER_BUCKET}/runs/$1/source.tar.gz"
}

# start_task <run-id> <exec: yes|no> <command...>; prints the task ARN.
start_task() {
  local run_id="$1" exec="$2" command="" arg arn
  shift 2
  for arg in "$@"; do
    command="${command:+$command,}$(json_string "$arg")"
  done

  set -- --cluster "$RUNNER_CLUSTER" \
    --task-definition "$RUNNER_TASK_DEFINITION" \
    --launch-type FARGATE \
    --started-by remote.sh \
    --network-configuration "awsvpcConfiguration={subnets=[${RUNNER_SUBNETS}],securityGroups=[${RUNNER_SECURITY_GROUP}],assignPublicIp=ENABLED}" \
    --overrides "{\"containerOverrides\":[{\"name\":\"runner\",\"command\":[${command}],\"environment\":[{\"name\":\"RUN_ID\",\"value\":$(json_string "$run_id")}]}]}"
  [ "$exec" = yes ] && set -- "$@" --enable-execute-command

  arn="$(aws ecs run-task "$@" --query 'tasks[0].taskArn' --output text)"
  if [ -z "$arn" ] || [ "$arn" = "None" ]; then
    aws ecs run-task "$@" --query 'failures' --output text >&2 || true
    die "the task did not start"
  fi
  printf '%s\n' "$arn"
}

task_field() {
  aws ecs describe-tasks --cluster "$RUNNER_CLUSTER" --tasks "$1" --query "tasks[0].$2" --output text
}

# Streams the task's log until it stops, then exits with its exit code.
follow() {
  local arn="$1" task_id status code reason tail_pid
  task_id="${arn##*/}"
  echo "remote.sh: task $task_id; logs in $RUNNER_LOG_GROUP"

  aws logs tail "$RUNNER_LOG_GROUP" \
    --log-stream-name-prefix "runner/runner/${task_id}" \
    --follow --format short --since 1h &
  tail_pid=$!

  # Interrupting stops only the log stream. Stopping the task mid-apply would
  # leave the state lock held and the cluster half-changed.
  trap 'kill "$tail_pid" 2>/dev/null; echo; echo "remote.sh: stopped following; the task keeps running. Stop it with: aws ecs stop-task --cluster $RUNNER_CLUSTER --task $task_id" >&2; exit 130' INT

  status=""
  while [ "$status" != "STOPPED" ]; do
    sleep 5
    status="$(task_field "$arn" lastStatus)"
  done

  # CloudWatch delivers the last lines a few seconds late.
  sleep 10
  kill "$tail_pid" 2>/dev/null || true
  wait "$tail_pid" 2>/dev/null || true
  trap - INT

  code="$(task_field "$arn" 'containers[0].exitCode')"
  if [ "$code" = "None" ] || [ -z "$code" ]; then
    reason="$(task_field "$arn" stoppedReason)"
    die "the task stopped without running: $reason"
  fi
  return "$code"
}

case "$mode" in
  plan)
    run_id="$(new_run_id)"
    upload_source "$run_id"
    arn="$(start_task "$run_id" no plan "$@")"
    status=0
    follow "$arn" || status=$?
    [ "$status" -eq 0 ] && echo "remote.sh: to apply this plan: $0 apply $run_id"
    exit "$status"
    ;;

  apply)
    [ "$#" -eq 1 ] || die "usage: remote.sh apply <run-id>, with the id a plan run printed"
    aws s3 ls "s3://${RUNNER_BUCKET}/runs/$1/tfplan" > /dev/null || die "run $1 has no saved plan"
    arn="$(start_task "$1" no apply)"
    follow "$arn"
    ;;

  run)
    [ "$#" -gt 0 ] || die "usage: remote.sh run <tofu args>"
    run_id="$(new_run_id)"
    upload_source "$run_id"
    arn="$(start_task "$run_id" no run "$@")"
    follow "$arn"
    ;;

  shell)
    command -v session-manager-plugin > /dev/null || die "shell needs the AWS Session Manager plugin"
    arn="$(start_task none yes shell)"
    task_id="${arn##*/}"
    trap 'echo "remote.sh: stopping task $task_id"; aws ecs stop-task --cluster "$RUNNER_CLUSTER" --task "$arn" --query task.lastStatus --output text > /dev/null' EXIT
    echo "remote.sh: waiting for task $task_id to accept ECS Exec"
    until [ "$(task_field "$arn" "containers[0].managedAgents[?name=='ExecuteCommandAgent'].lastStatus | [0]")" = "RUNNING" ]; do
      [ "$(task_field "$arn" lastStatus)" = "STOPPED" ] && die "the task stopped: $(task_field "$arn" stoppedReason)"
      sleep 5
    done
    aws ecs execute-command --cluster "$RUNNER_CLUSTER" --task "$arn" --container runner --interactive --command /bin/bash
    ;;

  *) die "unknown mode $mode; see $0 --help" ;;
esac
