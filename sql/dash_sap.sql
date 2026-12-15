/* Dashboard: mensagens do SAP sem ACK = ainda em estado "Sent / Enviado" (nome em COMMONSTATUSLOV).
   Parametros: @d1, @d2 (so para o resultado 4; as pendentes contam-se sempre, sem filtro de data).
   "SAP" = MESSAGESYSTEM ou MESSAGESOURCE com SAP no nome; o resultado 2 mostra todos os sistemas, caso o nome seja outro. */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

CREATE TABLE #st (StatusId int PRIMARY KEY, Nome nvarchar(200), Pendente bit);
INSERT #st (StatusId, Nome, Pendente)
SELECT c.STATUSID, c.NAME, CASE WHEN LOWER(LTRIM(RTRIM(c.NAME))) IN ('sent', 'enviado', 'enviada') THEN 1 ELSE 0 END
FROM COMMONSTATUSLOV c
WHERE c.GROUPID = 'MESSAGEEXCHANGELOG.MESSAGESTATUS';

-- 1. pendentes do SAP, por tipo de mensagem
SELECT m.MESSAGETYPE AS Tipo, s.Nome AS Estado, COUNT(*) AS Mensagens,
       MIN(COALESCE(m.INITIALSENTDATETIME, m.LASTSENTDATETIME)) AS MaisAntiga,
       SUM(CASE WHEN DATEDIFF(MINUTE, COALESCE(m.INITIALSENTDATETIME, m.LASTSENTDATETIME), GETDATE()) > 60 THEN 1 ELSE 0 END)   AS MaisDe1h,
       SUM(CASE WHEN DATEDIFF(MINUTE, COALESCE(m.INITIALSENTDATETIME, m.LASTSENTDATETIME), GETDATE()) > 1440 THEN 1 ELSE 0 END) AS MaisDe24h
FROM MESSAGEEXCHANGELOG m
JOIN #st s ON s.StatusId = m.MESSAGESTATUS AND s.Pendente = 1
WHERE (m.MESSAGESYSTEM LIKE '%SAP%' OR m.MESSAGESOURCE LIKE '%SAP%')
GROUP BY m.MESSAGETYPE, s.Nome
ORDER BY Mensagens DESC;

-- 2. pendentes de qualquer sistema (para confirmar o nome do SAP)
SELECT m.MESSAGESYSTEM AS Sistema, m.MESSAGESOURCE AS Origem, COUNT(*) AS Mensagens
FROM MESSAGEEXCHANGELOG m
JOIN #st s ON s.StatusId = m.MESSAGESTATUS AND s.Pendente = 1
GROUP BY m.MESSAGESYSTEM, m.MESSAGESOURCE
ORDER BY Mensagens DESC;

-- 3. estados que existem e quais foram tratados como "sem ACK"
SELECT StatusId AS EstadoId, Nome AS Estado, Pendente AS TratadoComoSemAck FROM #st ORDER BY StatusId;

-- 4. mensagens do SAP no periodo, por estado
SELECT ISNULL(s.Nome, CAST(m.MESSAGESTATUS AS varchar(20))) AS Estado, COUNT(*) AS Mensagens
FROM MESSAGEEXCHANGELOG m
LEFT JOIN #st s ON s.StatusId = m.MESSAGESTATUS
WHERE (m.MESSAGESYSTEM LIKE '%SAP%' OR m.MESSAGESOURCE LIKE '%SAP%')
  AND COALESCE(m.INITIALSENTDATETIME, m.RECEIVEDDATETIME) >= @d1 AND COALESCE(m.INITIALSENTDATETIME, m.RECEIVEDDATETIME) < @d2
GROUP BY ISNULL(s.Nome, CAST(m.MESSAGESTATUS AS varchar(20)))
ORDER BY Mensagens DESC;
