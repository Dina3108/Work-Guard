require('dotenv').config();
const express = require('express');
const http = require('http');
const cors = require('cors');
const bodyParser = require('body-parser');
const { Server } = require('socket.io');
const mqtt = require('mqtt');
const { Pool } = require('pg');

const app = express();
app.use(cors());
app.use(bodyParser.json());

const server = http.createServer(app);
const io = new Server(server, {
  cors: { origin: '*', methods: ['GET', 'POST'] }
});

// PostgreSQL pool
const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
});

// MQTT client
const mqttClient = mqtt.connect(process.env.MQTT_URL, {
  clientId: 'backend_' + Math.random().toString(16).substr(2, 8),
  username: process.env.MQTT_USER,
  password: process.env.MQTT_PASS,
  rejectUnauthorized: false // for self‑signed certs in dev
});

mqttClient.on('connect', () => {
  console.log('Connected to MQTT broker');
  mqttClient.subscribe('factory/sensors', (err) => {
    if (err) console.error('Subscribe error', err);
  });
});

mqttClient.on('message', async (topic, message) => {
  try {
    const payload = JSON.parse(message.toString());
    // Insert sensor reading into DB
    const query = `INSERT INTO sensor_readings (device_id, zone_id, worker_id, timestamp, temperature, humidity, gas_value, distance_cm, machine_status, local_alarm)
                   VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`;
    const values = [
      payload.device_id,
      payload.zone_id,
      payload.worker_id,
      payload.timestamp,
      payload.sensors.temperature,
      payload.sensors.humidity,
      payload.sensors.gas_value,
      payload.sensors.distance_cm,
      payload.sensors.machine_status,
      payload.local_alarm
    ];
    await pool.query(query, values);
    // Emit to connected websocket clients
    io.emit('sensor_update', payload);
  } catch (e) {
    console.error('Error handling MQTT message', e);
  }
});

// Simple health endpoint
app.get('/api/health', (req, res) => {
  res.json({ status: 'ok' });
});

// Placeholder route modules (to be expanded)
app.use('/api/workers', require('./routes/workers'));
app.use('/api/zones', require('./routes/zones'));
app.use('/api/incidents', require('./routes/incidents'));
app.use('/api/alerts', require('./routes/alerts'));

io.on('connection', (socket) => {
  console.log('WebSocket client connected', socket.id);
  socket.on('disconnect', () => console.log('Client disconnected'));
});

const PORT = process.env.PORT || 3000;
server.listen(PORT, () => console.log(`Server listening on port ${PORT}`));
