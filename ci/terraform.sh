#!/usr/bin/env bash
set -euo pipefail
dir=$(mktemp -d "$RUNNER_TEMP/terraform.XXXXXXXX")
curl --proto '=https' -fsS --retry 3 https://releases.hashicorp.com/terraform/1.11.4/terraform_1.11.4_linux_amd64.zip -o "$dir/tf.zip"
echo "1ce994251c00281d6845f0f268637ba50c0005657eb3cf096b92f753b42ef4dc  $dir/tf.zip" | sha256sum -c -
unzip -q "$dir/tf.zip" terraform -d "$dir"
echo "$dir" >> "$GITHUB_PATH"
