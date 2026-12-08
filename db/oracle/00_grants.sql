-- =====================================================================
-- 00_grants.sql  -  Run once as SYSTEM in FREEPDB1.
-- The application user GPU_APP is created by the Docker container
-- (APP_USER setting). This gives it the extra privileges it needs.
-- =====================================================================
GRANT CREATE VIEW, CREATE JOB, CREATE TRIGGER, CREATE PROCEDURE TO gpu_app;
ALTER USER gpu_app QUOTA UNLIMITED ON users;
