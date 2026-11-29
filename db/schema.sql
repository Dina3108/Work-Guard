-- db/schema.sql
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Workers table
CREATE TABLE workers (
  worker_id VARCHAR PRIMARY KEY,
  name VARCHAR NOT NULL,
  rfid_uid VARCHAR UNIQUE NOT NULL,
  department VARCHAR
);

-- Zones table
CREATE TABLE zones (
  zone_id VARCHAR PRIMARY KEY,
  zone_name VARCHAR NOT NULL,
  risk_limit INT CHECK (risk_limit BETWEEN 0 AND 100)
);

-- Devices table
CREATE TABLE devices (
  device_id VARCHAR PRIMARY KEY,
  zone_id VARCHAR REFERENCES zones(zone_id),
  status VARCHAR
);

-- Sensor_Readings table
CREATE TABLE sensor_readings (
  id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
  device_id VARCHAR REFERENCES devices(device_id),
  zone_id VARCHAR REFERENCES zones(zone_id),
  worker_id VARCHAR REFERENCES workers(worker_id),
  timestamp TIMESTAMPTZ NOT NULL,
  temperature REAL,
  humidity REAL,
  gas_value REAL,
  distance_cm REAL,
  machine_status VARCHAR,
  local_alarm BOOLEAN
);

-- Worker_Activity table
CREATE TABLE worker_activity (
  id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
  worker_id VARCHAR REFERENCES workers(worker_id),
  zone_id VARCHAR REFERENCES zones(zone_id),
  entry_time TIMESTAMPTZ,
  exit_time TIMESTAMPTZ
);

-- Risk_Assessments table
CREATE TABLE risk_assessments (
  id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
  worker_id VARCHAR REFERENCES workers(worker_id),
  zone_id VARCHAR REFERENCES zones(zone_id),
  risk_score INT,
  severity VARCHAR,
  assessed_at TIMESTAMPTZ DEFAULT now()
);

-- Incidents table
CREATE TABLE incidents (
  incident_id VARCHAR PRIMARY KEY,
  worker_id VARCHAR REFERENCES workers(worker_id),
  zone_id VARCHAR REFERENCES zones(zone_id),
  description TEXT,
  reported_at TIMESTAMPTZ DEFAULT now()
);

-- Alerts table
CREATE TABLE alerts (
  alert_id VARCHAR PRIMARY KEY,
  recipient VARCHAR,
  alert_type VARCHAR,
  status VARCHAR,
  created_at TIMESTAMPTZ DEFAULT now()
);

-- Corrective_Actions table
CREATE TABLE corrective_actions (
  id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
  incident_id VARCHAR REFERENCES incidents(incident_id),
  action TEXT,
  assigned_to VARCHAR,
  status VARCHAR,
  created_at TIMESTAMPTZ DEFAULT now()
);
