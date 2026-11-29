// routes/alerts.js
const express = require('express');
const router = express.Router();

// GET /api/alerts - list alerts
router.get('/', async (req, res) => {
  res.json([]);
});

// POST /api/alerts/:id/acknowledge - acknowledge an alert
router.post('/:id/acknowledge', async (req, res) => {
  const { id } = req.params;
  // placeholder: return acknowledged status
  res.json({ alert_id: id, status: 'acknowledged' });
});

module.exports = router;
