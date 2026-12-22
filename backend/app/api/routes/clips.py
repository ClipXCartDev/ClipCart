"""Customer-facing catalog: browse/search/filter, detail, favorites, downloads."""
from __future__ import annotations

import uuid

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.db.session import get_db
from app.models import Category, Clip, ClipStatus, Download, Favorite, User
from app.schemas.catalog import CategoryOut, ClipListOut, ClipOut, DownloadOut
from datetime import datetime, timezone

from app.services.billing import assert_can_export, credits_left, current_subscription, paid_edit
from app.services.catalog import SORTS, browse_query, clip_to_out
from app.services.storage import storage

router = APIRouter(tags=["catalog"])


@router.get("/categories", response_model=list[CategoryOut])
def list_categories(db: Session = Depends(get_db)) -> list[CategoryOut]:
    return [CategoryOut.model_validate(c) for c in db.scalars(select(Category).order_by(Category.name)).all()]


@router.get("/clips", response_model=ClipListOut)
def list_clips(
    db: Session = Depends(get_db),
    q: str | None = None,
    category: str | None = None,
    genre: str | None = None,
    language: str | None = None,
    access: str | None = None,
    featured: bool | None = None,
    movie: str | None = None,
    max_duration: int | None = Query(None, ge=1, le=600),
    sort: str = "trending",
    limit: int = Query(20, ge=1, le=60),
    offset: int = Query(0, ge=0),
) -> ClipListOut:
    if sort not in SORTS:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, detail=f"sort must be one of {SORTS}")
    stmt = browse_query(
        db, q=q, category=category, genre=genre, language=language,
        access=access, featured=featured, movie=movie,
        max_duration=max_duration, sort=sort,
    )
    total = db.scalar(select(func.count()).select_from(stmt.subquery())) or 0
    rows = db.scalars(stmt.limit(limit).offset(offset)).all()
    return ClipListOut(items=[clip_to_out(c) for c in rows], total=total, limit=limit, offset=offset)


@router.get("/clips/facets")
def clip_facets(db: Session = Depends(get_db)) -> dict:
    """The values a browse filter can actually be set to.

    The app builds its filter sheet from this rather than from a hardcoded list,
    so the options can never offer a genre the catalogue does not have or miss
    one it just gained.
    """
    def distinct(col):
        rows = db.scalars(
            select(col)
            .where(Clip.status == ClipStatus.approved, col.isnot(None), col != "")
            .distinct()
            .order_by(col)
        ).all()
        return [r for r in rows if r]

    return {
        "genres": distinct(Clip.genre),
        "languages": distinct(Clip.language),
        "movies": distinct(Clip.movie_name),
    }


@router.get("/showcase")
def showcase(db: Session = Depends(get_db)) -> dict:
    """PUBLIC (no auth) — a few featured clips for the pre-login onboarding
    background. Returns preview (720p) + raw (full) + thumb URLs, from R2."""
    stmt = (
        select(Clip)
        .where(Clip.status == ClipStatus.approved, Clip.is_featured.is_(True), Clip.base_clip_path.isnot(None))
        .order_by(func.random())
        .limit(6)
    )
    items = []
    for c in db.scalars(stmt).all():
        items.append({
            # PUBLIC endpoint — 720p preview + thumb only. Never expose the full-res
            # `raw` original here (was a paywall bypass for anonymous users).
            "preview": storage.presign_download(f"previews/{c.id}.mp4", expires=3600),
            "thumb": storage.presign_download(f"thumbs/{c.id}.jpg", expires=3600),
        })
    return {"items": items}


@router.get("/app-config")
def app_config() -> dict:
    """PUBLIC — client config surfaced on web/app. Store links are env-driven so
    they can be changed from the backend without redeploying the web."""
    from app.core.config import settings
    return {
        "ios_url": settings.IOS_APP_URL or None,
        "android_url": settings.ANDROID_APP_URL or None,
        "apk_url": settings.APK_DIRECT_URL or None,
    }


@router.get("/assets/stickers")
def sticker_catalog() -> dict:
    """PUBLIC — emoji/sticker library hosted on R2. Returns categories with
    per-item presigned URLs (7-day) the app caches locally. Static + immutable."""
    import json
    try:
        raw = storage.presign_download("stickers/emoji_manifest.json", expires=60)
        import urllib.request
        with urllib.request.urlopen(raw, timeout=10) as r:
            manifest = json.loads(r.read())
    except Exception:
        return {"attribution": None, "categories": []}
    week = 7 * 24 * 3600
    for cat in manifest.get("categories", []):
        for it in cat.get("items", []):
            it["url"] = storage.presign_download(it["key"], expires=week)
    return manifest


@router.get("/clips/{slug}", response_model=ClipOut)
def get_clip(slug: str, db: Session = Depends(get_db)) -> ClipOut:
    clip = db.scalar(select(Clip).where(Clip.slug == slug, Clip.status == ClipStatus.approved))
    if not clip:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="Clip not found")
    return clip_to_out(clip)


def _approved_clip(db: Session, clip_id: uuid.UUID) -> Clip:
    clip = db.scalar(select(Clip).where(Clip.id == clip_id, Clip.status == ClipStatus.approved))
    if not clip:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="Clip not found")
    return clip


@router.post("/clips/{clip_id}/favorite", status_code=status.HTTP_201_CREATED)
def add_favorite(clip_id: uuid.UUID, user: User = Depends(get_current_user), db: Session = Depends(get_db)) -> dict:
    _approved_clip(db, clip_id)
    exists = db.scalar(select(Favorite).where(Favorite.user_id == user.id, Favorite.clip_id == clip_id))
    if not exists:
        db.add(Favorite(user_id=user.id, clip_id=clip_id))
        db.commit()
    return {"favorited": True}


@router.delete("/clips/{clip_id}/favorite")
def remove_favorite(clip_id: uuid.UUID, user: User = Depends(get_current_user), db: Session = Depends(get_db)) -> dict:
    row = db.scalar(select(Favorite).where(Favorite.user_id == user.id, Favorite.clip_id == clip_id))
    if row:
        db.delete(row)
        db.commit()
    return {"favorited": False}


@router.get("/me/favorites", response_model=list[ClipOut])
def my_favorites(user: User = Depends(get_current_user), db: Session = Depends(get_db)) -> list[ClipOut]:
    stmt = select(Clip).join(Favorite, Favorite.clip_id == Clip.id).where(Favorite.user_id == user.id).order_by(Favorite.created_at.desc())
    return [clip_to_out(c) for c in db.scalars(stmt).all()]


@router.post("/clips/{clip_id}/download", status_code=status.HTTP_201_CREATED)
def record_download(
    clip_id: uuid.UUID,
    resolution: str = "1080p",
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> dict:
    clip = _approved_clip(db, clip_id)
    assert_can_export(db, user, clip)  # Pro-access + monthly quota gate (§2, §11.3)
    db.add(Download(user_id=user.id, clip_id=clip_id, resolution=resolution))
    clip.downloads += 1
    db.commit()
    return {"recorded": True, "downloads": clip.downloads}


def _edit_state(db: Session, user: User, clip: Clip) -> dict:
    sub = current_subscription(db, user)
    paid = paid_edit(db, user, clip, sub)
    return {
        "charged": paid is not None,
        "exported": bool(paid is not None and paid.exported_at is not None),
        "exported_at": paid.exported_at if paid is not None else None,
        "credits_left": credits_left(db, user, sub),
        "subscribed": sub is not None,
    }


@router.get("/clips/{clip_id}/edit-state")
def edit_state(
    clip_id: uuid.UUID,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> dict:
    """Where this customer stands with this clip: not charged yet / paid /
    exported at least once. Drives the player's Edit / Continue / Edit again
    button. An exported clip stays editable (client, 2026-12-22)."""
    return _edit_state(db, user, _approved_clip(db, clip_id))


@router.post("/clips/{clip_id}/download-url")
def download_url(
    clip_id: uuid.UUID,
    resolution: str = "1080p",
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> dict:
    """Access-gated presigned GET URL for the base clip. Charges ONE credit the
    first time this customer opens this clip in the period; reopening the same
    clip returns the URL without charging again (one edit == one purchase)."""
    clip = _approved_clip(db, clip_id)
    paid = assert_can_export(db, user, clip)
    if not clip.base_clip_path:
        raise HTTPException(status.HTTP_409_CONFLICT, detail="Clip has no uploaded file")
    charged = paid is None
    if charged:
        paid = Download(user_id=user.id, clip_id=clip_id, resolution=resolution)
        db.add(paid)
        clip.downloads += 1
        db.commit()
        db.refresh(paid)
    return {
        "url": storage.presign_download(clip.base_clip_path),
        "downloads": clip.downloads,
        "charged": charged,
        "exported": paid.exported_at is not None,
        "credits_left": credits_left(db, user, current_subscription(db, user)),
    }


@router.post("/clips/{clip_id}/finalize")
def finalize_edit(
    clip_id: uuid.UUID,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> dict:
    """Note the first export of the paid edit. It does not close the clip: the
    customer can edit and export it again without another credit. Idempotent."""
    clip = _approved_clip(db, clip_id)
    paid = paid_edit(db, user, clip, current_subscription(db, user))
    if paid is None:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            detail={"code": "not_charged", "message": "Open the clip in the editor first."},
        )
    if paid.exported_at is None:
        paid.exported_at = datetime.now(timezone.utc)
        db.commit()
    return _edit_state(db, user, clip)


@router.post("/clips/{clip_id}/preview-url")
def preview_url(
    clip_id: uuid.UUID,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> dict:
    """Presigned GET for the optimized in-app preview (reels player) — a small 720p
    H.264+AAC transcode (fast streaming, real audio). Viewing is free.

    The full-res `raw` original is ONLY returned when the user is actually allowed
    to export this clip (Pro-access + monthly quota) — otherwise a free user could
    grab the paywalled full-quality file straight from this 'preview' endpoint."""
    clip = _approved_clip(db, clip_id)
    if not clip.base_clip_path:
        raise HTTPException(status.HTTP_409_CONFLICT, detail="Clip has no uploaded file")
    key = f"previews/{clip.id}.mp4"
    out = {"url": storage.presign_download(key, expires=3600)}
    # gate the raw original behind the same rule as export
    try:
        assert_can_export(db, user, clip)
        out["raw"] = storage.presign_download(clip.base_clip_path, expires=3600)
    except HTTPException:
        pass  # not entitled → preview only, no full-res leak
    return out


@router.get("/me/downloads", response_model=list[DownloadOut])
def my_downloads(user: User = Depends(get_current_user), db: Session = Depends(get_db)) -> list[DownloadOut]:
    rows = db.execute(
        select(Download, Clip.title).join(Clip, Clip.id == Download.clip_id)
        .where(Download.user_id == user.id).order_by(Download.created_at.desc())
    ).all()
    return [
        DownloadOut(id=d.id, clip_id=d.clip_id, clip_title=title, resolution=d.resolution, created_at=d.created_at)
        for d, title in rows
    ]
