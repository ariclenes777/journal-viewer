require('dotenv').config();
const express = require('express');
const sql = require('mssql');
const path = require('path');

const MAX_ROWS = parseInt(process.env.MAX_ROWS || '20000', 10);

const config = {
  server: process.env.DB_SERVER,
  database: process.env.DB_NAME,
  user: process.env.DB_USER,
  password: process.env.DB_PASSWORD,
  options: {
    encrypt: process.env.DB_ENCRYPT === 'true',
    trustServerCertificate: process.env.DB_TRUST_CERT !== 'false',
    useUTC: true // mostra a data/hora tal como está guardada, sem conversão de fuso
  },
  pool: { max: 5, min: 0, idleTimeoutMillis: 30000 },
  requestTimeout: 60000
};
if (process.env.DB_INSTANCE) config.options.instanceName = process.env.DB_INSTANCE;
else config.port = parseInt(process.env.DB_PORT || '1433', 10);

let poolPromise;
function getPool() {
  if (!poolPromise) {
    poolPromise = new sql.ConnectionPool(config).connect().catch((err) => {
      poolPromise = null; // permite tentar de novo no próximo pedido
      throw err;
    });
  }
  return poolPromise;
}

const app = express();
app.use(express.static(path.join(__dirname, 'public')));

app.get('/api/journal', async (req, res) => {
  const date = String(req.query.date || '');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
    return res.status(400).json({ error: 'Data inválida. Usa o formato AAAA-MM-DD.' });
  }
  try {
    const pool = await getPool();
    // Intervalo em vez de FORMAT(): usa índices e evita o erro 'mm' (minutos) vs 'MM' (mês)
    const result = await pool
      .request()
      .input('d', sql.VarChar(10), date)
      .input('max', sql.Int, MAX_ROWS + 1)
      .query(`
        SELECT TOP (@max) *
        FROM JOURNAL
        WHERE ENTRYDATETIME >= CAST(@d AS date)
          AND ENTRYDATETIME <  DATEADD(DAY, 1, CAST(@d AS date))
        ORDER BY ENTRYDATETIME ASC
      `);
    const truncated = result.recordset.length > MAX_ROWS;
    const rows = truncated ? result.recordset.slice(0, MAX_ROWS) : result.recordset;
    const columns = Object.keys(result.recordset.columns || rows[0] || {});
    res.json({ date, columns, rows, truncated, max: MAX_ROWS });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Falha na consulta à base de dados: ' + err.message });
  }
});

const port = parseInt(process.env.PORT || '3000', 10);
app.listen(port, () => console.log(`Journal Viewer em http://localhost:${port}`));
