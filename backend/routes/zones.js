// routes/zones.js
const express = require('express');
const router = express.Router();

// GET /api/zones - list all zones
router.get('/', async (req, res) => {
  res.json([]);
});

// GET /api/zones/:id - zone details
router.get('/:id', async (req, res) => {
  const { id } = req.params;
  res.json({ zone_id: id, zone_name: `Zone ${id}`, risk_limit: 70 });
});

module.exports = router;
