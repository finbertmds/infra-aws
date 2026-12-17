"""CustomerRI rules that configuration cannot express.

``phone_hash``: the phone number arrives split in three columns (市外局番/市内局番/加入者番号).
They are joined, normalised to digits and hashed with the job's HMAC key (the same key as
the e-mail hashes), so the raw number is never stored. The helper columns ``phone_*`` are
declared with ``"stage": false`` and are removed from the record here.
"""
from __future__ import annotations

import hashlib
import hmac
import re
from typing import Any, Dict, List, Optional, Tuple


def phone_digits(*parts: Optional[str]) -> Optional[str]:
    digits = re.sub(r"[^0-9]", "", "".join(p or "" for p in parts))
    return digits or None


def row_hook(record: Dict[str, Any], row_no: int, hmac_key: Optional[bytes]) -> List[Tuple[Optional[str], str, str]]:
    digits = phone_digits(record.pop("phone_area", None), record.pop("phone_city", None),
                          record.pop("phone_local", None))
    errors: List[Tuple[Optional[str], str, str]] = []
    if digits is None:
        record["phone_hash"] = None
    elif not 10 <= len(digits) <= 11:
        errors.append(("phone_hash", "INVALID_PHONE", "phone number must have 10 or 11 digits"))
    elif not hmac_key:
        errors.append(("phone_hash", "HMAC_KEY_MISSING", "HMAC key not configured"))
    else:
        record["phone_hash"] = hmac.new(hmac_key, digits.encode("ascii"), hashlib.sha256).hexdigest()
    return errors
