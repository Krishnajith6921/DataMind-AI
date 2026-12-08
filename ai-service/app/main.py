"""DataMind AI API.

Run from the project root:
  .venv/Scripts/python -m uvicorn app.main:app --app-dir ai-service --reload
Then open http://127.0.0.1:8000/docs for the interactive API documentation.
"""
import re
import uuid
from contextlib import asynccontextmanager

import oracledb
from fastapi import Depends, FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware

from .api import batches, stats
from .config import settings
from .db import close_pool, get_conn, open_pool

_SAFE_ID = re.compile(r"^[A-Za-z0-9._-]{1,64}$")


@asynccontextmanager
async def lifespan(_app: FastAPI):
    open_pool()          # one pool for the life of the server
    yield
    close_pool()


app = FastAPI(
    title="DataMind AI API",
    version="0.1.0",
    description="Upload customer files and run the Oracle data-quality pipeline: "
                "import, validate, detect duplicates, load to the customer master.",
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=[o.strip() for o in settings.cors_origins.split(",") if o.strip()],
    allow_methods=["*"],
    allow_headers=["*"],
    expose_headers=["X-Correlation-ID"],
)


@app.middleware("http")
async def correlation_id(request: Request, call_next):
    """Every request gets a correlation id: the caller's (if safe) or a new one.

    It is passed to Oracle (see db.get_conn) and returned in the response header,
    so a request can be traced through audit rows and incidents.
    """
    incoming = request.headers.get("X-Correlation-ID", "")
    request.state.correlation_id = incoming if _SAFE_ID.match(incoming) else uuid.uuid4().hex
    response = await call_next(request)
    response.headers["X-Correlation-ID"] = request.state.correlation_id
    return response


@app.get("/api/health", tags=["health"], summary="Is the API up and can it reach Oracle?")
def health(conn: oracledb.Connection = Depends(get_conn)):
    with conn.cursor() as cur:
        cur.execute("select banner_full from v$version fetch first 1 row only")
        banner = cur.fetchone()
    return {"status": "ok", "database": banner[0].splitlines()[0] if banner else "unknown"}


app.include_router(batches.router)
app.include_router(stats.router)
