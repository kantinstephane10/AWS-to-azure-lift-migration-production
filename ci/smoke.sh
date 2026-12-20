#!/usr/bin/env bash
set -euo pipefail
target=alb
registered=$(terraform -chdir=infra output -json azure_backends_registered)
if [[ $registered == true ]]; then target=gateway; fi
url="http://$(terraform -chdir=infra output -raw "$target")"
for attempt in {1..20}; do
  if python3 tests/smoke.py "$url" && python3 tests/smoke.py "$url"; then exit 0; fi
  sleep 30
done
exit 1
