"""Read-only check of the dev branch's persistent Caddy integration contract."""

import sys
from pathlib import Path

IMPORT = "import /srv/waitlist/caddy/*.caddy"
MOUNT = "- /opt/dailycommit-waitlist:/srv/waitlist:ro"


def check(root: Path) -> None:
    checks = {
        "deploy/dev/Caddyfile": IMPORT,
        "docker-compose.dev.yml": MOUNT,
    }
    for path, required in checks.items():
        lines = (root / path).read_text().splitlines()
        if required not in [line.strip() for line in lines]:
            raise ValueError(
                f"{path} lacks persistent waitlist support. Stop: a future dev deployment "
                "would remove the waitlist. See docs/waitlist.md before deploying."
            )


if __name__ == "__main__":
    try:
        check(Path(sys.argv[1] if len(sys.argv) > 1 else "."))
    except (OSError, ValueError) as error:
        raise SystemExit(str(error)) from error
    print("Persistent dev Caddy integration is present.")
