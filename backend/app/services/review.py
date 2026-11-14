"""Publishing a clip without an admin, while that is switched on."""
from __future__ import annotations

from datetime import datetime, timezone

from app.core.config import settings
from app.models import Clip, ClipStatus


def auto_publish(clip: Clip) -> bool:
    """Approve [clip] if AUTO_APPROVE_UPLOADS is on and it is ready to be seen.

    "Ready" is the same rule an admin's approval enforces: a preview and a
    poster exist. Without them a customer gets a blank tile and an editor that
    will not open, so skipping review must not skip that. The caller commits.
    """
    if not settings.AUTO_APPROVE_UPLOADS:
        return False
    if clip.status != ClipStatus.pending or clip.media_status != "ready":
        return False
    clip.status = ClipStatus.approved
    clip.review_note = None
    clip.published_at = datetime.now(timezone.utc)
    return True
