import os

import pymysql
from fastapi import FastAPI, HTTPException

app = FastAPI(title="AWS Deployment Platform")


@app.get("/")
def root():
    return {
        "message": "Redirect From AWS Deployment Platform",
        "status": {
            "statuscode": 200,
            "status": "running OK"
        }
    }


@app.get("/health")
def health():
    raise HTTPException(status_code=500, detail="broken on purpose")


@app.get("/db-check")
def db_check():
    try:
        conn = pymysql.connect(
            host=os.environ["DB_HOST"],
            user=os.environ["DB_USER"],
            password=os.environ["DB_PASSWORD"],
            database=os.environ["DB_NAME"],
            connect_timeout=5,
        )
        with conn.cursor() as cur:
            cur.execute("SELECT VERSION()")
            version = cur.fetchone()[0]
        conn.close()
        return {"db": "connected", "mysql_version": version}
    except Exception as e:
        print(f"db-check failed: {type(e).__name__}: {e}")
        raise HTTPException(status_code=503, detail="database unreachable")