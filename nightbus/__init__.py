from __future__ import annotations

import os
from pathlib import Path

from flask import Flask

from . import db as db_module
from . import service as service_module
from .web import bp


def create_app(test_config: dict | None = None) -> Flask:
    app = Flask(__name__)
    app.config.from_mapping(
        SECRET_KEY=os.environ.get("NIGHTBUS_SECRET_KEY", "nightbus-local-dev"),
        DATABASE=os.environ.get(
            "NIGHTBUS_DB",
            str(Path(app.root_path).parent / "data" / "nightbus.sqlite3"),
        ),
        SAMPLES_DIR=os.environ.get(
            "NIGHTBUS_SAMPLES",
            str(Path(app.root_path).parent / "samples"),
        ),
        MAX_CONTENT_LENGTH=16 * 1024 * 1024,
    )
    if test_config:
        app.config.update(test_config)

    db_module.init_db(app.config["DATABASE"])
    # One-shot repair of databases created before diff baselines were tracked.
    # Runs inside a short-lived connection so the SQLite volume keeps working
    # unchanged and historical batch diffs become version-accurate.
    repair_conn = db_module.connect(app.config["DATABASE"])
    try:
        service_module.backfill_legacy_baselines(repair_conn)
    finally:
        repair_conn.close()
    app.register_blueprint(bp)

    @app.context_processor
    def inject_globals():
        return {"app_name": "夜班公交接驳核对台"}

    return app
