# main.py
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel
import uvicorn
import os
import json
import pandas as pd
from sklearn.ensemble import RandomForestClassifier
from sklearn.ensemble import IsolationForest
import joblib
import psycopg2
from psycopg2.extras import RealDictCursor

app = FastAPI(title="Factory Safety AI Engine")

# Load models (placeholders). In production replace with trained models.
MODEL_DIR = os.getenv("MODEL_DIR", "/app/models")
rf_path = os.path.join(MODEL_DIR, "random_forest.pkl")
iso_path = os.path.join(MODEL_DIR, "isolation_forest.pkl")

if os.path.exists(rf_path):
    rf_model = joblib.load(rf_path)
else:
    rf_model = None

if os.path.exists(iso_path):
    iso_model = joblib.load(iso_path)
else:
    iso_model = None

# Database connection (reuse same DB as backend)
DATABASE_URL = os.getenv("DATABASE_URL")

def get_db_conn():
    return psycopg2.connect(DATABASE_URL, cursor_factory=RealDictCursor)

class SensorPayload(BaseModel):
    device_id: str
    zone_id: str
    worker_id: str
    timestamp: str
    sensors: dict
    local_alarm: bool

def compute_risk(payload: dict) -> dict:
    # Simple rule‑based fallback if models are unavailable
    score = 0
    s = payload.get("sensors", {})
    temp = s.get("temperature", 0)
    gas = s.get("gas_value", 0)
    dist = s.get("distance_cm", 0)
    if temp > 38:
        score += 15
    if gas > 400:
        score += 20
    if dist < 30:
        score += 30
    if payload.get("local_alarm"):
        score += 25
    # cap to 100
    score = min(score, 100)
    # classification
    if score < 20:
        severity = "SAFE"
    elif score < 40:
        severity = "MODERATE"
    elif score < 70:
        severity = "HIGH"
    else:
        severity = "CRITICAL"
    return {"risk_score": score, "severity": severity}

@app.post("/api/risk")
async def ingest(payload: SensorPayload):
    data = payload.dict()
    # compute risk
    risk = compute_risk(data)
    # store in DB
    try:
        conn = get_db_conn()
        cur = conn.cursor()
        insert_sql = """
        INSERT INTO risk_assessments (worker_id, zone_id, risk_score, severity)
        VALUES (%s, %s, %s, %s)
        """
        cur.execute(insert_sql, (data["worker_id"], data["zone_id"], risk["risk_score"], risk["severity"]))
        conn.commit()
        cur.close()
        conn.close()
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))
    return {"status": "ok", "risk": risk}

if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8000)
