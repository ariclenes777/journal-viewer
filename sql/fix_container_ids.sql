SET XACT_ABORT ON;  -- qualquer erro desfaz tudo
-- Parametros: @depositRef VARCHAR(30), @prefix VARCHAR(20), @note VARCHAR(30), @commit BIT
-- Poe um espaco entre o prefixo e o numero nos IDs das caixas e paletes de UM deposito
-- (B251 -> B 251, B13405 -> B 13405). Tambem troca o espaco fixo (CHAR(160)) por espaco normal.

---------------------------------------------------------------
-- 1. LOCALIZAR O DEPÓSITO
---------------------------------------------------------------
SELECT '1. LOCALIZAR O DEPÓSITO' AS StepMarker;

DECLARE @depId BIGINT;
SELECT @depId = DEPOSITID FROM DEPOSIT WHERE DEPOSITREFERENCE = @depositRef;

IF @depId IS NULL
BEGIN
    RAISERROR('DEPÓSITO %s NÃO FOI ENCONTRADO.', 16, 1, @depositRef);
    RETURN;
END;

SELECT 'DEPOSIT FOUND' AS CheckName, DEPOSITID, DEPOSITREFERENCE, DEPOSITSTATUS
FROM DEPOSIT WHERE DEPOSITID = @depId;

---------------------------------------------------------------
-- 2. CALCULAR OS IDs NOVOS
---------------------------------------------------------------
SELECT '2. CALCULAR OS IDs NOVOS' AS StepMarker;

IF OBJECT_ID('tempdb..#map') IS NOT NULL DROP TABLE #map;
IF OBJECT_ID('tempdb..#block') IS NOT NULL DROP TABLE #block;
IF OBJECT_ID('tempdb..#refs') IS NOT NULL DROP TABLE #refs;

CREATE TABLE #map
(
    dcId BIGINT PRIMARY KEY,
    oldNum VARCHAR(60) NOT NULL,
    oldParent VARCHAR(60) NULL,
    newNum VARCHAR(60) NOT NULL,
    newParent VARCHAR(60) NULL,
    kind VARCHAR(10) NOT NULL,
    changed BIT NOT NULL
);
CREATE TABLE #block (Reason VARCHAR(200), Detail VARCHAR(400));

DECLARE @pfx VARCHAR(20) = LTRIM(RTRIM(@prefix));
DECLARE @plen INT = LEN(@pfx);

;WITH s AS
(
    SELECT DC.DEPOSITCONTAINERID AS dcId,
           DC.CONTAINERNUMBER AS oldNum,
           DC.INITIALCONTAINERNMB AS oldParent,
           REPLACE(DC.CONTAINERNUMBER, CHAR(160), ' ') AS n1,
           REPLACE(DC.INITIALCONTAINERNMB, CHAR(160), ' ') AS p1
    FROM DEPOSITCONTAINER DC
    WHERE DC.DEPOSITID = @depId
)
INSERT #map (dcId, oldNum, oldParent, newNum, newParent, kind, changed)
SELECT dcId, oldNum, oldParent, x.newNum, x.newParent,
       CASE WHEN oldNum = oldParent THEN 'Palete' ELSE 'Caixa' END,
       CASE WHEN x.newNum COLLATE Latin1_General_BIN <> oldNum COLLATE Latin1_General_BIN
              OR ISNULL(x.newParent, '') COLLATE Latin1_General_BIN <> ISNULL(oldParent, '') COLLATE Latin1_General_BIN
            THEN 1 ELSE 0 END
FROM s
CROSS APPLY
(
    SELECT
        CASE WHEN n1 LIKE @pfx + '[0-9]%' THEN @pfx + ' ' + SUBSTRING(n1, @plen + 1, 60) ELSE n1 END AS newNum,
        CASE WHEN p1 LIKE @pfx + '[0-9]%' THEN @pfx + ' ' + SUBSTRING(p1, @plen + 1, 60) ELSE p1 END AS newParent
) x;

CREATE INDEX ix_map_old ON #map (oldNum);

SELECT 'RESUMO' AS CheckName,
       COUNT(*) AS TotalNoDeposito,
       SUM(CASE WHEN kind = 'Palete' THEN 1 ELSE 0 END) AS Paletes,
       SUM(CASE WHEN kind = 'Caixa' THEN 1 ELSE 0 END) AS Caixas,
       SUM(CASE WHEN changed = 1 THEN 1 ELSE 0 END) AS ASerAlterados,
       SUM(CASE WHEN changed = 0 THEN 1 ELSE 0 END) AS JaCorretos
FROM #map;

SELECT 'ALTERAÇÕES PREVISTAS' AS StepMarker;
SELECT kind AS Tipo, oldNum AS IdAntes, newNum AS IdDepois, oldParent AS PaleteAntes, newParent AS PaleteDepois
FROM #map WHERE changed = 1
ORDER BY CASE WHEN kind = 'Palete' THEN 0 ELSE 1 END, newNum;

SELECT 'UNIDADES (DEPOSITCONTAINERITEMUNIT) A ALTERAR' AS StepMarker;
SELECT m.kind AS Tipo, u.CONTAINERNUMBER AS IdAntes, m.newNum AS IdDepois, COUNT(*) AS Unidades
FROM DEPOSITCONTAINERITEMUNIT u
JOIN #map m ON m.oldNum = u.CONTAINERNUMBER AND m.changed = 1
WHERE u.DEPOSITID = @depId
GROUP BY m.kind, u.CONTAINERNUMBER, m.newNum
ORDER BY m.kind DESC, m.newNum;

---------------------------------------------------------------
-- 3. VERIFICAÇÕES (BLOQUEIOS)
---------------------------------------------------------------
IF NOT EXISTS (SELECT 1 FROM #map)
    INSERT #block VALUES ('Este depósito não tem caixas/paletes em DEPOSITCONTAINER.', @depositRef);

IF NOT EXISTS (SELECT 1 FROM #map WHERE changed = 1) AND EXISTS (SELECT 1 FROM #map)
    INSERT #block VALUES ('Nada para alterar: todos os IDs já estão no formato pedido.', @pfx);

INSERT #block
SELECT 'Já foi recebido (RECEIVINGID preenchido) — o ID pode já estar noutras tabelas.', CAST(COUNT(*) AS VARCHAR(20)) + ' linhas'
FROM DEPOSITCONTAINER DC
WHERE DC.DEPOSITID = @depId AND COALESCE(DC.RECEIVINGID, 0) <> 0
HAVING COUNT(*) > 0;

INSERT #block
SELECT 'IDs novos repetidos dentro deste depósito.', m.newNum
FROM #map m WHERE m.changed = 1
GROUP BY m.newNum HAVING COUNT(*) > 1;

INSERT #block
SELECT 'O ID novo já existe noutro registo de DEPOSITCONTAINER.', m.newNum
FROM #map m
WHERE m.changed = 1
  AND EXISTS (SELECT 1 FROM DEPOSITCONTAINER o
              WHERE o.CONTAINERNUMBER = m.newNum
                AND o.DEPOSITCONTAINERID NOT IN (SELECT dcId FROM #map));

-- Procurar os IDs antigos noutras tabelas (colunas com nome de barcode / container number)
CREATE TABLE #refs (TableName SYSNAME, ColumnName SYSNAME, Hits BIGINT);
DECLARE @sql NVARCHAR(MAX) = N'';
SELECT @sql += N'INSERT #refs SELECT ''' + s.name + N'.' + t.name + N''', ''' + c.name + N''', COUNT_BIG(*) FROM '
             + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) + N' x WHERE x.' + QUOTENAME(c.name)
             + N' COLLATE DATABASE_DEFAULT IN (SELECT oldNum COLLATE DATABASE_DEFAULT FROM #map WHERE changed = 1);' + CHAR(10)
FROM sys.columns c
JOIN sys.tables t ON t.object_id = c.object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.types ty ON ty.user_type_id = c.user_type_id
WHERE ty.name IN ('varchar', 'nvarchar', 'char', 'nchar')
  AND (c.name LIKE '%BARCODE%' OR c.name LIKE '%CONTAINERNUMBER%' OR c.name LIKE '%CONTAINERNMB%' OR c.name = 'CONTAINERID')
  AND NOT (s.name = 'dbo' AND t.name IN ('DEPOSITCONTAINER', 'DEPOSITCONTAINERITEMUNIT'))   -- estas duas sao alteradas pela ferramenta
  AND EXISTS (SELECT 1 FROM #map WHERE changed = 1);
IF LEN(@sql) > 0 EXEC sp_executesql @sql;

DELETE FROM #refs WHERE Hits = 0;

-- As referencias noutras tabelas NAO bloqueiam: se o deposito ainda nao foi recebido (verificado acima),
-- essas linhas pertencem a outros depositos que reutilizaram os mesmos IDs (ex.: depositos de teste ja invalidados).
-- Ficam listadas, com amostras, para confirmares.

SELECT 'AVISO: o ID antigo existe noutras tabelas (não bloqueia — ver amostras)' AS StepMarker;
SELECT TableName AS Tabela, ColumnName AS Coluna, Hits AS Linhas FROM #refs ORDER BY TableName;

DECLARE @rt SYSNAME, @rc SYSNAME, @rq NVARCHAR(MAX);
DECLARE refcur CURSOR LOCAL FAST_FORWARD FOR SELECT TableName, ColumnName FROM #refs ORDER BY TableName;
OPEN refcur;
FETCH NEXT FROM refcur INTO @rt, @rc;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @rq = N'SELECT ''AMOSTRA: ' + @rt + N'.' + @rc + N' (até 5 linhas)'' AS StepMarker; '
            + N'SELECT TOP 5 x.* FROM ' + QUOTENAME(PARSENAME(@rt, 2)) + N'.' + QUOTENAME(PARSENAME(@rt, 1))
            + N' x WHERE x.' + QUOTENAME(@rc) + N' COLLATE DATABASE_DEFAULT IN (SELECT oldNum COLLATE DATABASE_DEFAULT FROM #map WHERE changed = 1);';
    EXEC sp_executesql @rq;
    FETCH NEXT FROM refcur INTO @rt, @rc;
END;
CLOSE refcur; DEALLOCATE refcur;

SELECT 'VERIFICAÇÕES: BLOQUEIOS (0 = pode gravar)' AS StepMarker;
SELECT Reason AS Motivo, Detail AS Detalhe FROM #block;

IF @commit = 1 AND EXISTS (SELECT 1 FROM #block)
BEGIN
    RAISERROR('GRAVAÇÃO BLOQUEADA: ver bloqueios na simulação (%s).', 16, 1, @depositRef);
    RETURN;
END;

---------------------------------------------------------------
-- 4. ALTERAR (a simulação desfaz no fim)
---------------------------------------------------------------
IF NOT EXISTS (SELECT 1 FROM #block)
BEGIN
    DECLARE @expected INT = (SELECT COUNT(*) FROM #map WHERE changed = 1);
    DECLARE @done INT;
    DECLARE @unitsExpected INT =
        (SELECT COUNT(*) FROM DEPOSITCONTAINERITEMUNIT u
         JOIN #map m ON m.oldNum = u.CONTAINERNUMBER AND m.changed = 1
         WHERE u.DEPOSITID = @depId);
    DECLARE @unitsDone INT;

    BEGIN TRAN;

    UPDATE DC
    SET CONTAINERNUMBER = m.newNum,
        INITIALCONTAINERNMB = m.newParent
    FROM DEPOSITCONTAINER DC
    JOIN #map m ON m.dcId = DC.DEPOSITCONTAINERID
    WHERE m.changed = 1;
    SET @done = @@ROWCOUNT;

    IF @done <> @expected
        RAISERROR('Foram alteradas %d linhas, esperadas %d. Tudo desfeito.', 16, 1, @done, @expected);

    UPDATE u
    SET CONTAINERNUMBER = m.newNum
    FROM DEPOSITCONTAINERITEMUNIT u
    JOIN #map m ON m.oldNum = u.CONTAINERNUMBER AND m.changed = 1
    WHERE u.DEPOSITID = @depId;
    SET @unitsDone = @@ROWCOUNT;

    IF @unitsDone <> @unitsExpected
        RAISERROR('Unidades alteradas: %d, esperadas %d. Tudo desfeito.', 16, 1, @unitsDone, @unitsExpected);

    SELECT 'UPDATE DEPOSITCONTAINERITEMUNIT (linhas alteradas)' AS StepMarker;
    SELECT @unitsDone AS UnidadesAlteradas, @unitsExpected AS UnidadesEsperadas;

    SELECT 'UPDATE DEPOSITCONTAINER (estado depois da alteração)' AS StepMarker;
    SELECT DC.DEPOSITCONTAINERID, m.kind AS Tipo, DC.CONTAINERNUMBER AS IdAgora, DC.INITIALCONTAINERNMB AS PaleteAgora,
           LEN(DC.CONTAINERNUMBER) AS Tamanho
    FROM DEPOSITCONTAINER DC
    JOIN #map m ON m.dcId = DC.DEPOSITCONTAINERID
    WHERE m.changed = 1
    ORDER BY CASE WHEN m.kind = 'Palete' THEN 0 ELSE 1 END, DC.CONTAINERNUMBER;

    IF @commit = 1
        COMMIT TRAN;
    ELSE
        ROLLBACK TRAN;
END;
