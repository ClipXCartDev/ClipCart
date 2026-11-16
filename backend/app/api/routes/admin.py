"""Admin: approval workflow, feature clips, manage categories."""
from __future__ import annotations

import re
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.deps import require_role
from app.db.session import get_db
from app.models import (
    Category,
    Clip,
    ClipStatus,
    Payout,
    PayoutStatus,
    Plan,
    Role,
    Subscription,
    SubStatus,
    User,
)
from app.schemas.billing import GrantIn, PlanCreate, PlanOut, PlanUpdate
from app.schemas.catalog import CategoryCreate, CategoryOut, ClipOut, ReviewIn
from app.schemas.payout import PayoutOut
from app.services import presets as preset_service
from app.services.catalog import clip_to_out

router = APIRouter(prefix="/admin", tags=["admin"])
admin_only = require_role(Role.admin)


def _get_clip(db: Session, clip_id: uuid.UUID) -> Clip:
    clip = db.get(Clip, clip_id)
    if not clip:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="Clip not found")
    return clip


@router.get("/clips", response_model=list[ClipOut])
def admin_list_clips(status_filter: str | None = None, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> list[ClipOut]:
    stmt = select(Clip).order_by(Clip.created_at.desc())
    if status_filter:
        stmt = stmt.where(Clip.status == ClipStatus(status_filter))
    return [clip_to_out(c) for c in db.scalars(stmt).all()]


@router.post("/clips/{clip_id}/approve", response_model=ClipOut)
def approve(clip_id: uuid.UUID, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> ClipOut:
    clip = _get_clip(db, clip_id)
    # A clip with no preview and no poster reaches the customer as a blank tile
    # whose player shows nothing and whose editor refuses to open - and the
    # credit is spent getting there. Approval is the one place that can stop it.
    if clip.media_status != "ready":
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            detail={
                "code": "media_not_ready",
                "message": {
                    "pending": "This clip's preview is still being prepared. Try again shortly.",
                    "failed": "This clip's preview could not be made, so it cannot be published. "
                              "Ask the creator to re-upload.",
                }.get(clip.media_status, "This clip has no preview yet."),
                "media_status": clip.media_status,
                "media_error": clip.media_error,
            },
        )
    clip.status = ClipStatus.approved
    clip.review_note = None
    clip.published_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(clip)
    return clip_to_out(clip)


@router.post("/clips/{clip_id}/rederive", response_model=ClipOut)
def rederive(clip_id: uuid.UUID, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> ClipOut:
    """Make a clip's preview and poster again from its original.

    For when the way previews are made changes - the muted ones made before
    previews kept their sound - or one came out wrong. The clip stays as it is
    otherwise; it is off the catalogue for the few seconds the worker takes,
    because the catalogue never lists a clip whose media is not ready.
    """
    clip = _get_clip(db, clip_id)
    if not clip.base_clip_path:
        raise HTTPException(status.HTTP_409_CONFLICT, detail="This clip has no original to make a preview from.")
    clip.media_status = "pending"
    clip.media_error = None
    clip.media_attempts = 0
    clip.media_claimed_at = None
    db.commit()
    db.refresh(clip)
    return clip_to_out(clip)


@router.post("/clips/{clip_id}/reject", response_model=ClipOut)
def reject(clip_id: uuid.UUID, body: ReviewIn, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> ClipOut:
    clip = _get_clip(db, clip_id)
    clip.status = ClipStatus.rejected
    clip.review_note = body.note
    db.commit()
    db.refresh(clip)
    return clip_to_out(clip)


@router.post("/clips/{clip_id}/request-changes", response_model=ClipOut)
def request_changes(clip_id: uuid.UUID, body: ReviewIn, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> ClipOut:
    clip = _get_clip(db, clip_id)
    clip.status = ClipStatus.changes
    clip.review_note = body.note
    db.commit()
    db.refresh(clip)
    return clip_to_out(clip)


@router.post("/clips/{clip_id}/feature", response_model=ClipOut)
def toggle_feature(clip_id: uuid.UUID, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> ClipOut:
    clip = _get_clip(db, clip_id)
    if clip.status != ClipStatus.approved:
        raise HTTPException(status.HTTP_409_CONFLICT, detail="Only approved clips can be featured")
    clip.is_featured = not clip.is_featured
    db.commit()
    db.refresh(clip)
    return clip_to_out(clip)


@router.post("/categories", response_model=CategoryOut, status_code=status.HTTP_201_CREATED)
def create_category(body: CategoryCreate, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> CategoryOut:
    slug = re.sub(r"[^a-z0-9]+", "-", body.name.lower()).strip("-")
    if db.scalar(select(Category).where(Category.slug == slug)):
        raise HTTPException(status.HTTP_409_CONFLICT, detail="Category exists")
    cat = Category(name=body.name, slug=slug)
    db.add(cat)
    db.commit()
    db.refresh(cat)
    return CategoryOut.model_validate(cat)


# --- Plans & pricing (§11.3) ---

@router.get("/plans", response_model=list[PlanOut])
def admin_list_plans(_: User = Depends(admin_only), db: Session = Depends(get_db)) -> list[PlanOut]:
    return [PlanOut.model_validate(p) for p in db.scalars(select(Plan).order_by(Plan.sort_order)).all()]


@router.post("/plans", response_model=PlanOut, status_code=status.HTTP_201_CREATED)
def create_plan(body: PlanCreate, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> PlanOut:
    slug = re.sub(r"[^a-z0-9]+", "-", body.name.lower()).strip("-")
    if db.scalar(select(Plan).where(Plan.slug == slug)):
        raise HTTPException(status.HTTP_409_CONFLICT, detail="Plan exists")
    plan = Plan(
        name=body.name, slug=slug, price_usd=body.price_usd, export_limit=body.export_limit,
        quality=body.quality, max_devices=body.max_devices, features=body.features, sort_order=body.sort_order,
    )
    db.add(plan)
    db.commit()
    db.refresh(plan)
    return PlanOut.model_validate(plan)


@router.put("/plans/{plan_id}", response_model=PlanOut)
def update_plan(plan_id: uuid.UUID, body: PlanUpdate, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> PlanOut:
    plan = db.get(Plan, plan_id)
    if not plan:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="Plan not found")
    for k, v in body.model_dump(exclude_unset=True).items():
        setattr(plan, k, v)
    db.commit()
    db.refresh(plan)
    return PlanOut.model_validate(plan)


# --- Editor payouts (§11.4) — manual settlement ---

def _payout_out(p: Payout, editor_name: str | None) -> PayoutOut:
    return PayoutOut(
        id=p.id, editor_id=p.editor_id, editor_name=editor_name, amount=float(p.amount),
        status=p.status.value, note=p.note, created_at=p.created_at, paid_at=p.paid_at,
    )


@router.get("/payouts", response_model=list[PayoutOut])
def list_payouts(status_filter: str | None = None, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> list[PayoutOut]:
    stmt = select(Payout, User.name).join(User, User.id == Payout.editor_id).order_by(Payout.created_at.desc())
    if status_filter:
        stmt = stmt.where(Payout.status == PayoutStatus(status_filter))
    return [_payout_out(p, name) for p, name in db.execute(stmt).all()]


def _get_pending_payout(db: Session, payout_id: uuid.UUID) -> Payout:
    p = db.get(Payout, payout_id)
    if not p:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="Payout not found")
    if p.status != PayoutStatus.pending:
        raise HTTPException(status.HTTP_409_CONFLICT, detail="Payout already processed")
    return p


@router.post("/payouts/{payout_id}/mark-paid", response_model=PayoutOut)
def mark_paid(payout_id: uuid.UUID, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> PayoutOut:
    p = _get_pending_payout(db, payout_id)
    p.status = PayoutStatus.paid
    p.paid_at = datetime.now(timezone.utc)
    db.commit()
    db.refresh(p)
    editor = db.get(User, p.editor_id)
    return _payout_out(p, editor.name if editor else None)


@router.post("/payouts/{payout_id}/reject", response_model=PayoutOut)
def reject_payout(payout_id: uuid.UUID, body: ReviewIn, _: User = Depends(admin_only), db: Session = Depends(get_db)) -> PayoutOut:
    p = _get_pending_payout(db, payout_id)
    p.status = PayoutStatus.rejected
    p.note = body.note
    db.commit()
    db.refresh(p)
    editor = db.get(User, p.editor_id)
    return _payout_out(p, editor.name if editor else None)


# --- Users + dashboard stats ---

@router.get("/users")
def list_users(_: User = Depends(admin_only), db: Session = Depends(get_db)) -> list[dict]:
    rows = db.scalars(select(User).order_by(User.created_at.desc())).all()
    return [
        {"id": str(u.id), "name": u.name, "email": u.email, "role": u.role.value, "created_at": u.created_at.isoformat()}
        for u in rows
    ]


@router.post("/users/{user_id}/role")
def set_role(
    user_id: uuid.UUID,
    body: dict,
    me: User = Depends(admin_only),
    db: Session = Depends(get_db),
) -> dict:
    """Make somebody a creator, or stop them being one.

    Until this existed a creator could only be made by someone with a shell on
    the database, which meant the people who run this could not onboard one at
    all — and creators are where every clip comes from.
    """
    target = db.get(User, user_id)
    if target is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="User not found")
    raw = str(body.get("role", "")).strip().lower()
    try:
        role = Role(raw)
    except ValueError:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail={
                "code": "invalid_role",
                "message": f"role must be one of {[r.value for r in Role]}",
            },
        )
    if target.id == me.id:
        # Demoting yourself is how the last admin locks everybody out of the
        # console; there is no undo for it from inside the product.
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            detail={"code": "self_role", "message": "Change someone else's role, not your own."},
        )
    target.role = role
    db.commit()
    return {"id": str(target.id), "email": target.email, "role": target.role.value}


@router.post("/users/{user_id}/grant")
def grant_subscription(
    user_id: uuid.UUID,
    body: GrantIn,
    _: User = Depends(admin_only),
    db: Session = Depends(get_db),
) -> dict:
    """Comp / manually activate a plan for a user (support, testing, promos).
    Expires any active subscription first so exactly one is live."""
    target = db.get(User, user_id)
    if target is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="User not found")
    plan = db.scalar(select(Plan).where(Plan.slug == body.plan_slug))
    if plan is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, detail="Plan not found")
    now = datetime.now(timezone.utc)
    for s in db.scalars(select(Subscription).where(
        Subscription.user_id == target.id, Subscription.status == SubStatus.active
    )).all():
        s.status = SubStatus.expired
    sub = Subscription(
        user_id=target.id, plan_id=plan.id, status=SubStatus.active,
        started_at=now, expires_at=now + timedelta(days=body.days),
    )
    db.add(sub)
    db.commit()
    return {"user": target.email, "plan": plan.slug, "expires_at": sub.expires_at.isoformat()}


@router.get("/stats")
def stats(_: User = Depends(admin_only), db: Session = Depends(get_db)) -> dict:
    def count(model, *where) -> int:
        stmt = select(func.count()).select_from(model)
        for w in where:
            stmt = stmt.where(w)
        return db.scalar(stmt) or 0

    return {
        "users": count(User),
        "active_subscriptions": count(Subscription, Subscription.status == SubStatus.active),
        "pending_approvals": count(Clip, Clip.status == ClipStatus.pending),
        "pending_payouts": count(Payout, Payout.status == PayoutStatus.pending),
        "approved_clips": count(Clip, Clip.status == ClipStatus.approved),
    }


# ── caption presets ──────────────────────────────────────────────────────────
# What a customer's captions can look like in one tap is a product decision,
# and a product decision that needs an app release to change is one nobody
# makes. These two endpoints are the whole mechanism.


@router.get("/caption-presets")
def get_caption_presets(_: User = Depends(admin_only), db: Session = Depends(get_db)) -> dict:
    return {"presets": preset_service.get(db), "defaults": preset_service.defaults()}


@router.put("/caption-presets")
def put_caption_presets(
    body: dict,
    _: User = Depends(admin_only),
    db: Session = Depends(get_db),
) -> dict:
    try:
        saved = preset_service.put(db, body.get("presets"))
    except ValueError as e:
        # The message names the preset and the field; it is written to be shown.
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(e))
    return {"presets": saved}
