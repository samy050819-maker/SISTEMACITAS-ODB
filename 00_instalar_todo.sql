-- =============================================================================
-- 00_instalar_todo.sql
-- Script maestro de instalación y compilación completa de la base de datos
-- Sistema de Citas Médicas (Oracle 21c XE - esquema SISTEMACITASMEDICAS)
--
-- Uso recomendado (con soporte completo UTF-8 para tildes y ñ):
--   set NLS_LANG=AMERICAN_AMERICA.AL32UTF8
--   sqlplus SISTEMACITASMEDICAS/SISTEMACITASMEDICAS2026@localhost:1521/xe @00_instalar_todo.sql
--
-- También ejecutable en SQL Developer / PL/SQL Developer desde esta carpeta.
-- Nota: Si prefieres importar esquema + datos + objetos sin ejecutar scripts
-- paso a paso, utiliza el archivo binario sistemacitasmedicas.dmp incluido
-- en este repositorio mediante la utilidad `imp` de Oracle.
-- =============================================================================

SET DEFINE OFF;
SET SQLBLANKLINES ON;
SET SERVEROUTPUT ON;

PROMPT >>> [1/7] Creando tablas, secuencias, indices y restricciones (01_ddl_completo_oracle.sql)...
@@01_ddl_completo_oracle.sql

PROMPT >>> [2/7] Compilando paquetes PL/SQL, triggers y politicas base (02_plsql_triggers_vpd_completo.sql)...
@@02_plsql_triggers_vpd_completo.sql

PROMPT >>> [3/7] Aplicando configuracion VPD CLIENT_IDENTIFIER (5_vpd_client_identifier.sql)...
@@5_vpd_client_identifier.sql

PROMPT >>> [4/7] Aplicando migracion de roles, auth y documentos (6_migracion_roles_auth_documentos.sql)...
@@6_migracion_roles_auth_documentos.sql

PROMPT >>> [5/7] Aplicando correcciones de farmacia, prescripcion, auditoria y agendas (7_correccion_farmacia_prescripcion_auditoria_agendas.sql)...
@@7_correccion_farmacia_prescripcion_auditoria_agendas.sql

PROMPT >>> [6/7] Normalizando citas y bloques de 90 minutos (8_normalizar_citas_fechas_y_90min.sql)...
@@8_normalizar_citas_fechas_y_90min.sql

PROMPT >>> [7/7] Compilando PKG_NOTIFICACIONES y triggers de auditoria de estados (9_notificaciones_y_soporte_stitch.sql)...
@@9_notificaciones_y_soporte_stitch.sql

PROMPT >>> Recompilando esquema completo para asegurar objetos VALID...
BEGIN
    DBMS_UTILITY.COMPILE_SCHEMA(schema => USER, compile_all => FALSE);
END;
/

PROMPT >>> Estado final de paquetes y triggers:
SELECT OBJECT_NAME, OBJECT_TYPE, STATUS
FROM USER_OBJECTS
WHERE OBJECT_TYPE IN ('PACKAGE', 'PACKAGE BODY', 'TRIGGER', 'FUNCTION', 'PROCEDURE')
ORDER BY OBJECT_TYPE, OBJECT_NAME;

PROMPT >>> Instalacion y compilacion finalizada.
