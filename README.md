# Journal Viewer

Interface web que mostra o conteúdo da tabela `JOURNAL` para um dia escolhido, ordenado por `ENTRYDATETIME`.

## Instalar e arrancar
1. Instalar Node.js 18 ou superior.
2. Nesta pasta: `npm install`
3. Copiar `.env.example` para `.env` e preencher os dados do SQL Server.
4. `npm start`
5. Abrir http://localhost:3000

## Nota sobre a query
A query original usava `format(ENTRYDATETIME, 'yyyy-mm-dd')`. Em SQL Server `mm` são **minutos**; o mês é `MM`.
Por isso a data podia ficar errada (ex.: 2026-**30**-22). A aplicação usa um intervalo
(`>= dia` e `< dia + 1`), que dá o resultado correto e é mais rápido.
