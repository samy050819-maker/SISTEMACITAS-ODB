-- =============================================================================
-- 00_instalar_todo.sql
-- Script maestro de instalación y compilación completa de la base de datos
-- Sistema VitaNexo (Oracle 21c XE - esquema SISTEMACITASMEDICAS)
--
-- USO RECOMENDADO (desde esquema nuevo con soporte UTF-8 para tildes y ñ):
--   set NLS_LANG=AMERICAN_AMERICA.AL32UTF8
--   sqlplus SISTEMACITASMEDICAS/SISTEMACITASMEDICAS2026@localhost:1521/xe @00_instalar_todo.sql
--
-- Nota: Si prefieres importar esquema + datos iniciales desde el binario
-- sistemacitasmedicas.dmp, primero ejecuta `imp` y luego este script para
-- asegurar todas las migraciones, paquetes y triggers actualizados.
-- Opcional al finalizar pruebas: ejecutar @11_limpiar_datos_prueba.sql.
-- =============================================================================

SET DEFINE OFF;
SET SQLBLANKLINES ON;
SET SERVEROUTPUT ON;

PROMPT >>> [1/9] Creando tablas, secuencias, indices y restricciones (01_ddl_completo_oracle.sql)...
@@01_ddl_completo_oracle.sql

PROMPT >>> [2/9] Compilando paquetes PL/SQL, triggers y politicas base (02_plsql_triggers_vpd_completo.sql)...
@@02_plsql_triggers_vpd_completo.sql

PROMPT >>> [3/9] Aplicando configuracion VPD CLIENT_IDENTIFIER (5_vpd_client_identifier.sql)...
@@5_vpd_client_identifier.sql

PROMPT >>> [4/9] Aplicando migracion de roles, auth y documentos (6_migracion_roles_auth_documentos.sql)...
@@6_migracion_roles_auth_documentos.sql

PROMPT >>> [5/9] Aplicando correcciones de farmacia, prescripcion, auditoria y agendas (7_correccion_farmacia_prescripcion_auditoria_agendas.sql)...
@@7_correccion_farmacia_prescripcion_auditoria_agendas.sql

PROMPT >>> [6/9] Normalizando citas y bloques de 90 minutos (8_normalizar_citas_fechas_y_90min.sql)...
@@8_normalizar_citas_fechas_y_90min.sql

PROMPT >>> [7/9] Compilando PKG_NOTIFICACIONES y triggers de auditoria de estados (9_notificaciones_y_soporte_stitch.sql)...
@@9_notificaciones_y_soporte_stitch.sql

PROMPT >>> [8/9] Aplicando optimizaciones de consultas y puente PL/SQL (10_optimizacion_consultas_y_puente.sql)...
@@10_optimizacion_consultas_y_puente.sql

PROMPT >>> [9/9] Aplicando ajustes de agendas (90 min) y alertas con nombre (12_ajustes_agendas_y_alertas.sql)...
@@12_ajustes_agendas_y_alertas.sql

PROMPT >>> Recompilando esquema completo para asegurar objetos VALID...
BEGIN
    DBMS_UTILITY.COMPILE_SCHEMA(schema => USER, compile_all => FALSE);
END;
/

PROMPT >>> Estado final de paquetes, funciones y triggers:
SELECT OBJECT_NAME, OBJECT_TYPE, STATUS
FROM USER_OBJECTS
WHERE OBJECT_TYPE IN ('PACKAGE', 'PACKAGE BODY', 'TRIGGER', 'FUNCTION', 'PROCEDURE')
ORDER BY OBJECT_TYPE, OBJECT_NAME;

PROMPT >>> Instalacion y compilacion finalizada.
