"""Read local included implementation fragments for host source-contract tests."""
from pathlib import Path
import re


def read_with_local_includes(path):
    """Expand quoted .inc implementations where the compiler includes them."""
    path = Path(path)
    source = path.read_text(encoding="utf-8")
    return re.sub(r'^\s*#include\s+"([^"\n]+\.inc)"[^\S\n]*$',
                  lambda match: read_with_local_includes(path.parent / match.group(1)),
                  source, flags=re.M)
