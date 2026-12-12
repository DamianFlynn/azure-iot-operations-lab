-- Reporting views over the `solar` Delta table, for the SQL analytics endpoint of a Fabric lakehouse.
-- The same three views as the older delivery's Azure SQL database, rewritten: that script created a table and a SQL login
-- for the edge to write to. Here the edge writes Delta, the lakehouse shortcut exposes it, and these views only read.
--
-- NOT YET RUN ON FABRIC (no capacity in the lab when this was written). Checked so far: parsed with Microsoft's
-- T-SQL parser for Fabric, and the same logic run on the lab's table (see docs/enterprise-analytics.md).
--
-- The timestamp is text in Delta (ISO 8601, UTC); style 127 reads it.

-- Latest reading of every inverter. The old view kept only the last 10 minutes, so it was empty whenever the edge was
-- quiet; this one always answers and says how old the answer is.
CREATE OR ALTER VIEW dbo.vw_current_power_status AS
WITH ranked AS (
    SELECT
        site_id,
        inverter_id,
        [source],
        TRY_CONVERT(datetime2(3), [timestamp], 127) AS reading_utc,
        current_power_kw,
        daily_generation_kwh,
        daily_export_kwh,
        ROW_NUMBER() OVER (PARTITION BY site_id, inverter_id ORDER BY [timestamp] DESC) AS rn
    FROM dbo.solar
)
SELECT
    site_id,
    inverter_id,
    [source],
    reading_utc,
    DATEDIFF(MINUTE, reading_utc, SYSUTCDATETIME()) AS minutes_old,
    current_power_kw,
    daily_generation_kwh,
    daily_export_kwh
FROM ranked
WHERE rn = 1;
GO

-- Power per hour and inverter. No date window inside the view: filter in the report.
CREATE OR ALTER VIEW dbo.vw_hourly_power_summary AS
WITH readings AS (
    SELECT
        site_id,
        inverter_id,
        TRY_CONVERT(datetime2(3), [timestamp], 127) AS reading_utc,
        current_power_kw
    FROM dbo.solar
)
SELECT
    site_id,
    inverter_id,
    CAST(reading_utc AS date) AS reading_date,
    DATEPART(HOUR, reading_utc) AS reading_hour,
    AVG(current_power_kw) AS avg_power_kw,
    MIN(current_power_kw) AS min_power_kw,
    MAX(current_power_kw) AS max_power_kw,
    COUNT(*) AS reading_count
FROM readings
GROUP BY site_id, inverter_id, CAST(reading_utc AS date), DATEPART(HOUR, reading_utc);
GO

-- Energy per day. The inverter's daily figures are running counters, so the day is the MAX. The old view used SUM, which
-- adds every reading of the counter together.
CREATE OR ALTER VIEW dbo.vw_daily_energy_summary AS
WITH readings AS (
    SELECT
        site_id,
        inverter_id,
        TRY_CONVERT(datetime2(3), [timestamp], 127) AS reading_utc,
        daily_generation_kwh,
        daily_export_kwh
    FROM dbo.solar
)
SELECT
    site_id,
    inverter_id,
    CAST(reading_utc AS date) AS reading_date,
    MAX(daily_generation_kwh) AS generation_kwh,
    MAX(daily_export_kwh) AS export_kwh,
    COUNT(*) AS reading_count
FROM readings
GROUP BY site_id, inverter_id, CAST(reading_utc AS date);
GO
