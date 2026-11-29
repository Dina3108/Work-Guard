// routes/workers.js
const express = require('express');
const router = express.Router();
// GET /api/workers - list all workers
router.get('/', async (req, res) => {
  // placeholder: return empty array
  res.json([]);
});
// GET /api/workers/:id - get worker details
router.get('/:id', async (req, res) => {
  const { id } = req.params;
  res.json({ worker_id: id, name: 'Sample Worker', rfid_uid: 'A12B34', department: 'Assembly' });
});
module.exports = router;
