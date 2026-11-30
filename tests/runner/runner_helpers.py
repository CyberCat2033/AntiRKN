"""Shared fixtures for runner tests."""
import json
import time


def insert_job_row(store, request, *, status, checkpoint, created=None):
    """Persist a job at a test-specified point in its lifecycle."""
    if created is None:
        created = time.time()
    with store.db:
        store.db.execute(
            'INSERT INTO jobs (id, request, status, checkpoint, sequence, cancel, created) '
            'VALUES (?, ?, ?, ?, 0, 0, ?)',
            (request['id'], json.dumps(request), status, checkpoint, created),
        )
