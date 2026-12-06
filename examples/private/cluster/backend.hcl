# The runner's bucket: the runner stage's bucket output. The runner passes
# this file to `tofu init -backend-config=backend.hcl` when it finds it.
bucket       = "REPLACE-with-the-runner-stage-bucket-output"
key          = "state/cluster.tfstate"
region       = "us-east-2"
encrypt      = true
use_lockfile = true
