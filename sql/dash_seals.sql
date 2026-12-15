/* Dashboard: CBS (barcode 000801...) com selos errados.
   Regra: cada CBS tem EXATAMENTE 2 selos; cada selo tem 16 digitos (ex.: 0000000000078157); os dois sao consecutivos (78157 e 78158);
   o selo lido (SCANNEDSEAL) coincide com o selo (SEAL); nenhum selo aparece em duas CBS.
   Fonte: INVENTORYCONTAINERSEAL ligada a INVENTORYCONTAINER (CONTAINERBARCODE) por INVENTORYCONTAINERID. Sem parametros. */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

IF COL_LENGTH('INVENTORYCONTAINERSEAL', 'INVENTORYCONTAINERID') IS NULL
BEGIN
    DECLARE @cols NVARCHAR(MAX) = (SELECT STRING_AGG(COLUMN_NAME, ', ') FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_NAME = 'INVENTORYCONTAINERSEAL');
    RAISERROR('INVENTORYCONTAINERSEAL nao tem a coluna INVENTORYCONTAINERID. Colunas existentes: %s', 16, 1, @cols);
    RETURN;
END;

DECLARE @hasCc BIT = CASE WHEN COL_LENGTH('INVENTORYCONTAINERSEAL', 'CASHCENTERID') IS NOT NULL
                           AND COL_LENGTH('INVENTORYCONTAINER', 'CASHCENTERID') IS NOT NULL THEN 1 ELSE 0 END;

CREATE TABLE #s (Cbs varchar(60), Seal varchar(100), Scanned varchar(100));
CREATE TABLE #cbs (Cbs varchar(60) PRIMARY KEY);

INSERT #cbs (Cbs)
SELECT DISTINCT CAST(ic.CONTAINERBARCODE AS varchar(60)) FROM INVENTORYCONTAINER ic WHERE ic.CONTAINERBARCODE LIKE '000801%';

DECLARE @sql NVARCHAR(MAX) = N'
INSERT #s (Cbs, Seal, Scanned)
SELECT CAST(ic.CONTAINERBARCODE AS varchar(60)), CAST(s.SEAL AS varchar(100)), CAST(s.SCANNEDSEAL AS varchar(100))
FROM INVENTORYCONTAINERSEAL s
JOIN INVENTORYCONTAINER ic ON ic.INVENTORYCONTAINERID = s.INVENTORYCONTAINERID'
  + CASE WHEN @hasCc = 1 THEN N' AND ic.CASHCENTERID = s.CASHCENTERID' ELSE N'' END + N'
WHERE ic.CONTAINERBARCODE LIKE ''000801%'';';
EXEC sp_executesql @sql;

;WITH dupSeal AS (SELECT Seal FROM #s GROUP BY Seal HAVING COUNT(DISTINCT Cbs) > 1),
per AS
(
    SELECT s.Cbs,
           COUNT(*) AS NumSelos,
           MIN(s.Seal) AS Selo1,
           MAX(s.Seal) AS Selo2,
           SUM(CASE WHEN s.Seal LIKE REPLICATE('[0-9]', 16) THEN 0 ELSE 1 END) AS FormatoErrado,
           SUM(CASE WHEN s.Scanned IS NOT NULL AND s.Scanned <> s.Seal THEN 1 ELSE 0 END) AS LidoDiferente,
           SUM(CASE WHEN s.Seal IN (SELECT Seal FROM dupSeal) THEN 1 ELSE 0 END) AS Repetido
    FROM #s s
    GROUP BY s.Cbs
),
flag AS
(
    SELECT p.*,
           CASE WHEN p.NumSelos = 2 AND p.FormatoErrado = 0
                 AND ABS(CAST(p.Selo1 AS decimal(20,0)) - CAST(p.Selo2 AS decimal(20,0))) <> 1 THEN 1 ELSE 0 END AS NaoConsecutivos
    FROM per p
)
SELECT *
INTO #bad
FROM flag
WHERE NumSelos <> 2 OR FormatoErrado > 0 OR LidoDiferente > 0 OR Repetido > 0 OR NaoConsecutivos = 1;

-- 1. resumo
SELECT (SELECT COUNT(*) FROM #cbs) AS CbsTotal,
       (SELECT COUNT(DISTINCT Cbs) FROM #s) AS CbsComSelos,
       (SELECT COUNT(*) FROM #cbs c WHERE NOT EXISTS (SELECT 1 FROM #s s WHERE s.Cbs = c.Cbs)) AS CbsSemSelos,
       (SELECT COUNT(*) FROM #bad WHERE NumSelos <> 2 OR FormatoErrado > 0 OR LidoDiferente > 0 OR Repetido > 0) AS CbsComErro,
       (SELECT COUNT(*) FROM #bad WHERE NaoConsecutivos = 1) AS CbsNaoConsecutivos,
       (SELECT COUNT(*) FROM #bad WHERE NumSelos <> 2) AS PorNumeroDeSelos,
       (SELECT COUNT(*) FROM #bad WHERE FormatoErrado > 0) AS PorFormato,
       (SELECT COUNT(*) FROM #bad WHERE LidoDiferente > 0) AS PorSeloLidoDiferente,
       (SELECT COUNT(*) FROM #bad WHERE Repetido > 0) AS PorSeloRepetido;

-- 2. lista (primeiras 300)
SELECT TOP 300 Cbs, NumSelos, Selo1, Selo2,
       CONCAT(CASE WHEN NumSelos <> 2 THEN 'Nº de selos = ' + CAST(NumSelos AS varchar(10)) + '; ' ELSE '' END,
              CASE WHEN FormatoErrado > 0 THEN 'Formato inválido; ' ELSE '' END,
              CASE WHEN LidoDiferente > 0 THEN 'Selo lido ≠ selo; ' ELSE '' END,
              CASE WHEN Repetido > 0 THEN 'Selo repetido noutra CBS; ' ELSE '' END,
              CASE WHEN NaoConsecutivos = 1 THEN 'Selos não consecutivos; ' ELSE '' END) AS Problema,
       CASE WHEN NumSelos <> 2 OR FormatoErrado > 0 OR LidoDiferente > 0 OR Repetido > 0 THEN 1 ELSE 0 END AS Grave
FROM #bad
ORDER BY Grave DESC, Cbs;
