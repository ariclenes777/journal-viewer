-- Instalado pela interface (botao 'Instalar procedimento') quando ainda nao existe na base de dados.
-- =============================================
-- Author:		Siju
-- Create date: 20-10-2026
-- Description:	To find the message from table MESSAGEEXCHANGELOG
-- =============================================
CREATE PROCEDURE [dbo].[usp_search_messages]
	-- Add the parameters for the stored procedure here
	@strcontent as NVARCHAR(30)
AS
BEGIN
	SET @strcontent = '%' + @strcontent + '%'

	select 
		m.MESSAGESOURCE			as SOURCE,
		m.MESSAGETYPE			as TYPE,
		m.MESSAGESYSTEM			as MESSAGESYSTEM,
		m.MESSAGEREFERENCEID	as REFID,
		CONVERT(VARCHAR(MAX), MESSAGECONTENT, 0) as MESSAGECONTENT,
		c.NAME					as MESSAGESTATUS,
		m.TRANSACTIONID	,
		m.INITIALSENTDATETIME,
		m.LASTSENTDATETIME,
		m.RECEIVEDDATETIME
from 
MESSAGEEXCHANGELOG m
left join COMMONSTATUSLOV C on
	c.GROUPID = 'MESSAGEEXCHANGELOG.MESSAGESTATUS' and
	c.STATUSID = m.MESSAGESTATUS
where CONVERT(VARCHAR(MAX), MESSAGECONTENT, 0) like  @strcontent
	Order by m.INITIALSENTDATETIMe desc , m.MESSAGESOURCE asc

END
