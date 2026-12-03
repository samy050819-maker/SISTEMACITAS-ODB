-- =============================================================================
-- 11_limpiar_datos_prueba.sql
-- Limpia únicamente los registros transaccionales generados durante pruebas
-- (citas, historias, recetas, incapacidades y logs de auditoría).
--
-- CONSERVA intactos:
--   - Usuarios y contraseñas (incluidas las cuentas demo)
--   - Perfiles (pacientes, médicos, farmacéuticos, recepcionistas, admin)
--   - Catálogos (parámetros, especialidades, medicamentos)
--   - Agendas médicas existentes (las bloques ocupados 402 vuelven a 401 Disponible)
-- =============================================================================

SET DEFINE OFF;
SET SERVEROUTPUT ON;

BEGIN
    -- 1. Borrar tablas hijas de movimientos clínicos y farmacia
    DELETE FROM SISTEMACITASMEDICAS.TBL_INCAPACIDADES;
    DELETE FROM SISTEMACITASMEDICAS.TBL_DETALLES_RECETAS;
    DELETE FROM SISTEMACITASMEDICAS.TBL_RECETAS_MEDICAS;
    DELETE FROM SISTEMACITASMEDICAS.TBL_HISTORIAS_CLINICAS;
    DELETE FROM SISTEMACITASMEDICAS.TBL_CITAS;

    -- 2. Liberar bloques de agenda que habían quedado ocupados (402 -> 401)
    UPDATE SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
    SET ID_ESTADO = 401
    WHERE ID_ESTADO = 402;

    -- 3. Restablecer stock mínimo saludable para pruebas de dispensación
    UPDATE SISTEMACITASMEDICAS.TBL_STOCK_FARMACIA
    SET STOCK_DISPONIBLE = GREATEST(STOCK_DISPONIBLE, STOCK_MINIMO + 30);

    -- 4. Limpiar LOG_AUDITORIA al final (después de los DELETE que disparan triggers)
    DELETE FROM SISTEMACITASMEDICAS.LOG_AUDITORIA;

    COMMIT;
    DBMS_OUTPUT.PUT_LINE('Limpieza completada: datos de prueba eliminados y usuarios/catálogos conservados.');
EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        RAISE;
END;
/
