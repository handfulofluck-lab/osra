"""OSRA AI engine. The deployment scope decides which scorer exists in the process.

Production mounts only `production_scoring` (ADR-0077): OSRA's own pinned models, with no staging route, no
keyword answer and no other provider. Every other scope keeps the development and staging routes.
"""

import asyncio
from contextlib import asynccontextmanager, suppress
from typing import Literal

from fastapi import FastAPI
from pydantic import BaseModel

import production_scoring


class AnalyzeRequest(BaseModel):
    text: str
    context: Literal["message", "search", "web", "chatbot", "bio"] = "message"
    child_age: int | None = None


class AnalyzeResponse(BaseModel):
    categories: dict[str, float]
    severity: Literal["info", "warning", "critical"]
    flagged: bool
    explanation: str
    model_version: str | None
    language: str
    cutoff: float
    path: Literal["own", "hybrid_second_look", "rules"]


def create_production_app() -> FastAPI:
    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        task = asyncio.create_task(production_scoring.run_production(production_scoring.scorer))
        yield
        task.cancel()
        with suppress(asyncio.CancelledError):
            await task

    production = FastAPI(title="OSRA AI Engine", version="0.1.0", lifespan=lifespan,
                         docs_url=None, redoc_url=None, openapi_url=None)
    production.include_router(production_scoring.router)
    return production


def create_development_app() -> FastAPI:
    from model import analyze_text
    from own_model_service import router as own_model_router, warmup_own_models_from_env
    from staging_qa import router as staging_qa_router

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        warmup_own_models_from_env()
        yield

    development = FastAPI(title="OSRA AI Engine", version="0.1.0", lifespan=lifespan)
    development.include_router(staging_qa_router)
    development.include_router(own_model_router)

    @development.get("/health")
    def health():
        return {"ok": True}

    @development.post("/analyze", response_model=AnalyzeResponse)
    def analyze(req: AnalyzeRequest):
        return analyze_text(req.text, req.context, req.child_age)

    return development


app = create_production_app() if production_scoring.production_scope() else create_development_app()
