SET XACT_ABORT ON;  -- qualquer erro desfaz tudo
SET NOCOUNT ON;
-- Parametros: @host NVARCHAR(100), @boUser NVARCHAR(100), @boPassword NVARCHAR(200), @commit BIT
-- Configuracoes a aplicar na VM depois do restore diario da base de producao:
--   URLs do BO e do MiddleTier a apontar para a VM, credenciais do BO, so a maquina M7 ativa
--   e a password de todos os utilizadores (OPERATOR) reposta para 1.
-- O procedimento usp_search_messages e instalado a parte pelo servidor (CREATE PROCEDURE tem de ser um batch proprio).
-- Com @commit = 0 corre tudo e desfaz no fim (simulacao).

---------------------------------------------------------------
-- 1. VERIFICAR O SERVIDOR
---------------------------------------------------------------
SELECT '1. VERIFICAR O SERVIDOR' AS StepMarker;

DECLARE @machine NVARCHAR(128) = CONVERT(NVARCHAR(128), SERVERPROPERTY('MachineName'));

SELECT @machine AS MAQUINA_SQL, @host AS MAQUINA_ESPERADA, DB_NAME() AS BASE_DADOS,
       CASE WHEN UPPER(@machine) = UPPER(@host) THEN 'OK' ELSE 'BLOQUEADO' END AS ESTADO;

IF UPPER(@machine) <> UPPER(@host)
BEGIN
    RAISERROR('ESTE SQL SERVER (%s) NAO E A VM CONFIGURADA (%s). NADA FOI ALTERADO.', 16, 1, @machine, @host);
    RETURN;
END;

DECLARE @cmsUrl NVARCHAR(200) = N'http://' + @host + N':6405';
DECLARE @boUrl  NVARCHAR(200) = N'http://' + @host + N':8080';
DECLARE @mtUrl  NVARCHAR(200) = N'http://' + @host + N':9080';

---------------------------------------------------------------
-- 2. ANTES
---------------------------------------------------------------
SELECT '2. ANTES' AS StepMarker;

SELECT 'FUNCTIONATTRIBUTE' AS TABELA, NAME,
       CASE WHEN NAME = 'sys.sec.bo.password' THEN '********' ELSE CONVERT(NVARCHAR(4000), VALUE) END AS VALOR
FROM FUNCTIONATTRIBUTE WHERE NAME LIKE 'sys.sec.bo.%'
UNION ALL
SELECT 'SYSTEMATTRIBUTE', NAME, CONVERT(NVARCHAR(4000), VALUE)
FROM SYSTEMATTRIBUTE WHERE NAME = 'MiddleTier.WebServer.Url';

SELECT COUNT(*) AS MAQUINAS_ATIVAS_EXCETO_M7
FROM MACHINETYPELOV WHERE MACHINETYPE <> 14 AND ISNULL(CONVERT(VARCHAR(10), NOLONGERUSED), '0') <> '1';

---------------------------------------------------------------
-- 3. APLICAR
---------------------------------------------------------------
SELECT '3. APLICAR' AS StepMarker;

BEGIN TRANSACTION;

DECLARE @log TABLE (ACAO VARCHAR(80), LINHAS INT);

IF NOT EXISTS (SELECT 1 FROM FUNCTIONATTRIBUTE WHERE NAME = 'sys.sec.bo.url')
BEGIN
    INSERT INTO FUNCTIONATTRIBUTE
    VALUES (1, 'sys.sec.bo.url', 'BO InfoView URL', 14, 'BO InfoView UR', @boUrl, NULL, 0);
    INSERT INTO @log VALUES ('INSERT sys.sec.bo.url (nao existia)', @@ROWCOUNT);
END;

UPDATE FUNCTIONATTRIBUTE SET VALUE = @cmsUrl WHERE NAME = 'sys.sec.bo.cmsName';
INSERT INTO @log VALUES ('sys.sec.bo.cmsName', @@ROWCOUNT);

UPDATE FUNCTIONATTRIBUTE SET VALUE = @boUrl WHERE NAME = 'sys.sec.bo.url';
INSERT INTO @log VALUES ('sys.sec.bo.url', @@ROWCOUNT);

UPDATE FUNCTIONATTRIBUTE SET VALUE = @boUser WHERE NAME = 'sys.sec.bo.userName';
INSERT INTO @log VALUES ('sys.sec.bo.userName', @@ROWCOUNT);

UPDATE FUNCTIONATTRIBUTE SET VALUE = @boPassword WHERE NAME = 'sys.sec.bo.password';
INSERT INTO @log VALUES ('sys.sec.bo.password', @@ROWCOUNT);

UPDATE SYSTEMATTRIBUTE SET VALUE = @mtUrl WHERE NAME = 'MiddleTier.WebServer.Url';
INSERT INTO @log VALUES ('MiddleTier.WebServer.Url', @@ROWCOUNT);

-- Desativar todas as maquinas menos a M7 (14)
UPDATE MACHINETYPELOV SET NOLONGERUSED = '1' WHERE MACHINETYPE <> 14;
INSERT INTO @log VALUES ('MACHINETYPELOV desativadas (exceto M7)', @@ROWCOUNT);

-- Password de todos os utilizadores reposta para 1 (hash de '1'), valida por 365 dias
UPDATE OPERATOR
SET PASSWORD = 'gpjn90XwM0nAFfFt/J1dc2ixVneD3n/Y',
    ACTIVESTARTDATE = GETDATE(),
    PASSWORDDATE = GETDATE() + 365,
    UPDATEDBY = 'Script-ng';
INSERT INTO @log VALUES ('OPERATOR password reposta para 1', @@ROWCOUNT);

SELECT ACAO, LINHAS FROM @log;

-- Atributos que deviam existir e nao existem (o UPDATE nao fez nada)
SELECT '4. PROBLEMAS' AS StepMarker;
SELECT ACAO AS ATRIBUTO_EM_FALTA FROM @log WHERE LINHAS = 0 AND ACAO NOT LIKE 'MACHINETYPELOV%' AND ACAO NOT LIKE 'OPERATOR%';

---------------------------------------------------------------
-- 5. DEPOIS (checklist)
---------------------------------------------------------------
SELECT '5. DEPOIS (CHECKLIST)' AS StepMarker;

SELECT 'FUNCTIONATTRIBUTE' AS TABELA, FUNCTIONID AS ID, NAME, CAPTION,
       CASE WHEN NAME = 'sys.sec.bo.password' THEN '********' ELSE CONVERT(NVARCHAR(4000), VALUE) END AS VALOR,
       NOLONGERUSED
FROM FUNCTIONATTRIBUTE WHERE NAME LIKE 'sys.sec.bo.%'
UNION ALL
SELECT 'SYSTEMATTRIBUTE', SYSTEMID, NAME, CAPTION, CONVERT(NVARCHAR(4000), VALUE), NOLONGERUSED
FROM SYSTEMATTRIBUTE
WHERE NAME IN ('MiddleTier.WebServer.Url', 'sys.sec.external.passwordLifetime',
               'sys.sec.external.passwordMaxLength', 'sys.sec.external.password');

SELECT MACHINETYPE, CONVERT(VARCHAR(10), NOLONGERUSED) AS NOLONGERUSED
FROM MACHINETYPELOV WHERE ISNULL(CONVERT(VARCHAR(10), NOLONGERUSED), '0') <> '1';

IF @commit = 1 COMMIT TRANSACTION; ELSE ROLLBACK TRANSACTION;
