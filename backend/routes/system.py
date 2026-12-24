"""System/status endpoints."""

from __future__ import annotations

from typing import Annotated

from fastapi import APIRouter, Depends, Request, Response
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field

from core.config import get_settings
from core.rate_limit import limiter, session_key
from database.models import User
from routes.app_distribution import render_landing_html
from services import client_error_log
from services.auth_service import get_current_user
from services.browse_service import BrowseService, get_browse_service

router = APIRouter(tags=["system"])

BrowseDep = Annotated[BrowseService, Depends(get_browse_service)]


class SystemStatus(BaseModel):
    status: str
    name: str
    version: str


class ClientError(BaseModel):
    """One distinct error on a device, with how often it was seen."""

    reference: str = Field(max_length=16)
    source: str = Field(max_length=80)
    type: str = Field(max_length=120)
    message: str = Field(max_length=1000)
    stack: str = Field(default="", max_length=4000)
    route: str = Field(default="", max_length=300)
    count: int = Field(default=1, ge=1, le=100_000)


class ClientErrorReport(BaseModel):
    version: str = Field(max_length=40)
    platform: str = Field(max_length=80)
    skin: str = Field(default="", max_length=20)
    errors: list[ClientError] = Field(min_length=1, max_length=20)


class SourceHealthSummary(BaseModel):
    """How many of the caller's sources are in each health state."""

    total: int
    ok: int
    failing: int
    dead: int
    unknown: int
    demoted: int


def _status() -> SystemStatus:
    settings = get_settings()
    return SystemStatus(
        status="online",
        name=settings.project_name,
        version=settings.version,
    )


@router.get("/", response_model=None)
def get_status(request: Request) -> HTMLResponse:
    """Root endpoint: the install page, unconditionally.

    This used to content-negotiate on ``Accept`` and fall back to the JSON
    status payload. That made the page a coin toss at the one URL people are
    actually handed to install the app: anything not asking for ``text/html``
    -- a curl, a link-preview fetcher, a terse in-app webview -- got raw JSON
    instead of a page it could act on.

    Nothing lost the JSON: it is byte-identical at ``/health``, which is what
    every consumer of it already uses (the mobile server-URL probe, the backend
    healthcheck in both compose files, ops/vps/deploy.sh). Checked before the
    change; no caller of ``/`` expected JSON.
    """
    return HTMLResponse(render_landing_html(request))


@router.get("/health", response_model=SystemStatus)
def health_check() -> SystemStatus:
    """Mobile-friendly health probe (JSON status).

    Deliberately unchanged: ``/`` and ``/health`` are the only two public
    (unauthenticated) routes on the API, so source health -- which says how many
    connectors this install has and how many are dead -- does not belong here.
    It is served from the authenticated route below instead.
    """
    return _status()


@router.get("/system/source-health", response_model=SourceHealthSummary)
def source_health_summary(service: BrowseDep) -> SourceHealthSummary:
    """Aggregate source reachability, for the status page's one-line banner.

    The per-source detail lives at ``GET /sources/health``; this is the count a
    status header needs without pulling ~151 rows. Counted over the sources the
    caller can actually see, so the 18+ gate holds here too -- a profile with
    adult content off must not learn how many adult sources exist by reading a
    total.
    """
    return SourceHealthSummary(**service.source_health_summary())


@router.post("/system/client-errors", status_code=204)
@limiter.limit("20/minute", key_func=session_key)
def report_client_errors(
    report: ClientErrorReport,
    request: Request,
    user: Annotated[User, Depends(get_current_user)],
) -> Response:
    """Record errors an app hit, so a "Something broke" page has a cause."""
    client_error_log.append(user.id, report.model_dump())
    return Response(status_code=204)
