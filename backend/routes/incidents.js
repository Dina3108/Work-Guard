// routes/incidents.js
const express = require('express');
const router = express.Router();

// GET /api/incidents - list incidents
router.get('/', async (req, res) => {
  res.json([]);
});

// POST /api/incidents - create incident
router.post('/', async (req, res) => {
  // placeholder: echo back payload
  const incident = req.body;
  incident.incident_id = 'INC_' + Date.now();
  res.status(201).json(incident);
});

module.exports = router;
