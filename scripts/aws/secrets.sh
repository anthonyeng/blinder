#!/usr/bin/env bash
# Put the server's secrets into AWS Secrets Manager - never into git, never into OpenTofu state,
# never printed (hard rule 8: the keys live only on the server).
#
#   <name>/app      ANTHROPIC_API_KEY, ELEVENLABS_API_KEY, DASHBOARD_PASSWORD, SESSION_SECRET,
#                   LIVEKIT_API_KEY, LIVEKIT_API_SECRET           (read by the ECS tasks)
#   <name>/livekit  LIVEKIT_API_KEY, LIVEKIT_API_SECRET           (read by the LiveKit host)
#
# ANTHROPIC_API_KEY, ELEVENLABS_API_KEY and DASHBOARD_PASSWORD come from ~/blinder/.env when set
# there (an empty or missing value keeps what the secret already has). SESSION_SECRET and the
# LiveKit key/secret are generated once and then kept. A missing dashboard password is generated.
#
#   scripts/aws/secrets.sh              (or: make aws-secrets)
source "$(dirname "$0")/common.sh"
need_aws
command -v python3 >/dev/null || die "python3 is required"

NAME="${BLINDER_NAME:-blinder}"
APP_SECRET="$NAME/app"
LIVEKIT_SECRET="$NAME/livekit"
aws secretsmanager describe-secret --secret-id "$APP_SECRET" >/dev/null 2>&1 ||
  die "secret $APP_SECRET does not exist yet. Run: make aws-apply"

WORK="$(mktemp -d)"
chmod 700 "$WORK"
trap 'rm -rf "$WORK"' EXIT

# The current value (if any) goes to a private file, never to the terminal or the command line.
aws secretsmanager get-secret-value --secret-id "$APP_SECRET" --query SecretString --output text \
  >"$WORK/current.json" 2>/dev/null || echo "{}" >"$WORK/current.json"

ENV_FILE="$ROOT/.env" WORK="$WORK" python3 - <<'PY'
import json, os, secrets, string
from pathlib import Path

work = Path(os.environ["WORK"])
try:
    current = json.loads((work / "current.json").read_text() or "{}")
except ValueError:
    current = {}

env = {}
env_file = Path(os.environ["ENV_FILE"])
if env_file.exists():
    for line in env_file.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            env[key.strip()] = value.strip().strip("'\"")

def keep(key: str, fresh: str = "") -> str:
    return current.get(key) or fresh

notes = []
app = {
    "ANTHROPIC_API_KEY": env.get("ANTHROPIC_API_KEY") or keep("ANTHROPIC_API_KEY"),
    "ELEVENLABS_API_KEY": env.get("ELEVENLABS_API_KEY") or keep("ELEVENLABS_API_KEY"),
    "SESSION_SECRET": keep("SESSION_SECRET", secrets.token_hex(32)),
    "LIVEKIT_API_KEY": keep("LIVEKIT_API_KEY", "API" + secrets.token_hex(6)),
    "LIVEKIT_API_SECRET": keep("LIVEKIT_API_SECRET", secrets.token_urlsafe(36)),
}
dashboard = env.get("DASHBOARD_PASSWORD", "")
if dashboard and dashboard != "change-me":
    app["DASHBOARD_PASSWORD"] = dashboard
    notes.append("dashboard password: the same as DASHBOARD_PASSWORD in your .env")
elif current.get("DASHBOARD_PASSWORD"):
    app["DASHBOARD_PASSWORD"] = current["DASHBOARD_PASSWORD"]
    notes.append("dashboard password: unchanged (stored in the secret)")
else:
    alphabet = string.ascii_letters + string.digits
    app["DASHBOARD_PASSWORD"] = "".join(secrets.choice(alphabet) for _ in range(20))
    notes.append("dashboard password: generated and stored only in the secret (see below to read it)")

for key in ("ANTHROPIC_API_KEY", "ELEVENLABS_API_KEY"):
    notes.append(f"{key}: {'set' if app[key] else 'EMPTY - add it to .env and run make aws-secrets again'}")

old = os.umask(0o077)  # the files below are readable by this user only
(work / "app.json").write_text(json.dumps(app))
(work / "livekit.json").write_text(
    json.dumps({k: app[k] for k in ("LIVEKIT_API_KEY", "LIVEKIT_API_SECRET")})
)
os.umask(old)
changed = {k for k in app if app[k] != current.get(k)}
(work / "notes.txt").write_text("\n".join(notes) + "\n")
(work / "livekit_changed").write_text("yes" if changed & {"LIVEKIT_API_KEY", "LIVEKIT_API_SECRET"} else "no")
(work / "changed").write_text("yes" if changed else "no")
PY

if [ "$(cat "$WORK/changed")" = "no" ]; then
  say "nothing changed in $APP_SECRET"
else
  aws secretsmanager put-secret-value --secret-id "$APP_SECRET" \
    --secret-string "file://$WORK/app.json" >/dev/null
  aws secretsmanager put-secret-value --secret-id "$LIVEKIT_SECRET" \
    --secret-string "file://$WORK/livekit.json" >/dev/null
  say "updated $APP_SECRET and $LIVEKIT_SECRET (values not shown)"
fi
sed 's/^/    /' "$WORK/notes.txt"

cat <<EOF
==> to read the dashboard password yourself:
    aws secretsmanager get-secret-value --profile $AWS_PROFILE --region $AWS_REGION --secret-id $APP_SECRET \\
      --query SecretString --output text | python3 -c 'import json,sys; print(json.load(sys.stdin)["DASHBOARD_PASSWORD"])'
EOF

if [ "$(cat "$WORK/changed")" = "yes" ]; then
  echo "==> running services read secrets when they start: run 'make aws-deploy' to restart them"
fi
if [ "$(cat "$WORK/livekit_changed")" = "yes" ]; then
  ASG="$NAME-livekit"
  if [ "$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query 'AutoScalingGroups[0].DesiredCapacity' --output text 2>/dev/null)" = "1" ]; then
    aws autoscaling start-instance-refresh --auto-scaling-group-name "$ASG" >/dev/null
    say "the LiveKit keys changed: replacing the LiveKit host so it picks them up"
  fi
fi
