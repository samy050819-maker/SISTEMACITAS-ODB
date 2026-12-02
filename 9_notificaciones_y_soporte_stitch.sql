-- =============================================================================
-- 9_notificaciones_y_soporte_stitch.sql
-- Soporte PL/SQL para notificaciones en tiempo real por rol y auditoría
-- automática de cambios de estado en TBL_CITAS y TBL_AGENDAS_MEDICOS.
-- Ejecutar conectado como SISTEMACITASMEDICAS (con NLS_LANG=AMERICAN_AMERICA.AL32UTF8 si usas sqlplus).
-- =============================================================================

SET SERVEROUTPUT ON;

-- -----------------------------------------------------------------------------
-- 1. Trigger de auditoría para cambios de estado en TBL_CITAS
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER SISTEMACITASMEDICAS.TRG_AUDIT_CITAS_ESTADO
AFTER UPDATE OF ID_ESTADO ON SISTEMACITASMEDICAS.TBL_CITAS
FOR EACH ROW
WHEN (OLD.ID_ESTADO <> NEW.ID_ESTADO)
DECLARE
    v_log_id       NUMBER;
    v_estado_antes VARCHAR2(100);
    v_estado_nuevo VARCHAR2(100);
BEGIN
    BEGIN
        SELECT VALOR INTO v_estado_antes FROM SISTEMACITASMEDICAS.TBL_PARAMETROS WHERE ID_PARAMETRO = :OLD.ID_ESTADO;
    EXCEPTION WHEN NO_DATA_FOUND THEN
        v_estado_antes := TO_CHAR(:OLD.ID_ESTADO);
    END;

    BEGIN
        SELECT VALOR INTO v_estado_nuevo FROM SISTEMACITASMEDICAS.TBL_PARAMETROS WHERE ID_PARAMETRO = :NEW.ID_ESTADO;
    EXCEPTION WHEN NO_DATA_FOUND THEN
        v_estado_nuevo := TO_CHAR(:NEW.ID_ESTADO);
    END;

    SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;

    INSERT INTO SISTEMACITASMEDICAS.LOG_AUDITORIA (
        ID_LOG, USUARIO_ORACLE, ACCION, TABLA_AFECTADA, DETALLES, FECHA_HORA
    ) VALUES (
        v_log_id,
        NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
        'UPDATE',
        'TBL_CITAS',
        SUBSTR('Cita id_cita=' || :NEW.ID_CITA || ': estado ' || v_estado_antes || ' -> ' || v_estado_nuevo, 1, 4000),
        SYSTIMESTAMP
    );
END;
/

-- -----------------------------------------------------------------------------
-- 2. Trigger de auditoría para cambios de estado en TBL_AGENDAS_MEDICOS
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER SISTEMACITASMEDICAS.TRG_AUDIT_AGENDAS_ESTADO
AFTER UPDATE OF ID_ESTADO ON SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
FOR EACH ROW
WHEN (OLD.ID_ESTADO <> NEW.ID_ESTADO)
DECLARE
    v_log_id       NUMBER;
    v_estado_antes VARCHAR2(100);
    v_estado_nuevo VARCHAR2(100);
BEGIN
    BEGIN
        SELECT VALOR INTO v_estado_antes FROM SISTEMACITASMEDICAS.TBL_PARAMETROS WHERE ID_PARAMETRO = :OLD.ID_ESTADO;
    EXCEPTION WHEN NO_DATA_FOUND THEN
        v_estado_antes := TO_CHAR(:OLD.ID_ESTADO);
    END;

    BEGIN
        SELECT VALOR INTO v_estado_nuevo FROM SISTEMACITASMEDICAS.TBL_PARAMETROS WHERE ID_PARAMETRO = :NEW.ID_ESTADO;
    EXCEPTION WHEN NO_DATA_FOUND THEN
        v_estado_nuevo := TO_CHAR(:NEW.ID_ESTADO);
    END;

    SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;

    INSERT INTO SISTEMACITASMEDICAS.LOG_AUDITORIA (
        ID_LOG, USUARIO_ORACLE, ACCION, TABLA_AFECTADA, DETALLES, FECHA_HORA
    ) VALUES (
        v_log_id,
        NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
        'UPDATE',
        'TBL_AGENDAS_MEDICOS',
        SUBSTR('Agenda id_agenda=' || :NEW.ID_AGENDA || ': estado ' || v_estado_antes || ' -> ' || v_estado_nuevo, 1, 4000),
        SYSTIMESTAMP
    );
END;
/

-- -----------------------------------------------------------------------------
-- 3. Paquete PKG_NOTIFICACIONES: Centro de alertas por rol en Topbar y Sidebar
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_NOTIFICACIONES AS

    FUNCTION fn_contar_stock_critico RETURN NUMBER;

    PROCEDURE prc_obtener_notificaciones(
        p_id_entidad IN  NUMBER,
        p_id_perfil  IN  NUMBER,
        p_cursor     OUT SYS_REFCURSOR
    );

END PKG_NOTIFICACIONES;
/

CREATE OR REPLACE PACKAGE BODY SISTEMACITASMEDICAS.PKG_NOTIFICACIONES AS

    FUNCTION fn_contar_stock_critico RETURN NUMBER IS
        v_total NUMBER := 0;
    BEGIN
        SELECT COUNT(*)
        INTO v_total
        FROM SISTEMACITASMEDICAS.TBL_STOCK_FARMACIA
        WHERE STOCK_DISPONIBLE < STOCK_MINIMO;
        RETURN v_total;
    END fn_contar_stock_critico;

    PROCEDURE prc_obtener_notificaciones(
        p_id_entidad IN  NUMBER,
        p_id_perfil  IN  NUMBER,
        p_cursor     OUT SYS_REFCURSOR
    ) IS
    BEGIN
        IF p_id_entidad = 104 THEN
            -- ADMINISTRADOR: Stock crítico + eventos DELETE recientes + recetas pendientes
            OPEN p_cursor FOR
                SELECT ID_REF, TIPO, SEVERIDAD, TITULO, MENSAJE, RUTA_DESTINO, FECHA_HORA
                FROM (
                    SELECT s.ID_MEDICAMENTO AS ID_REF,
                           'STOCK_CRITICO' AS TIPO,
                           'danger' AS SEVERIDAD,
                           'Stock crítico: ' || med.NOMBRE AS TITULO,
                           'Quedan ' || s.STOCK_DISPONIBLE || ' uds (mínimo requerido: ' || s.STOCK_MINIMO || ').' AS MENSAJE,
                           '/farmacia' AS RUTA_DESTINO,
                           TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA,
                           1 AS ORDEN
                    FROM SISTEMACITASMEDICAS.TBL_STOCK_FARMACIA s
                    JOIN SISTEMACITASMEDICAS.TBL_MEDICAMENTOS med ON s.ID_MEDICAMENTO = med.ID_MEDICAMENTO
                    WHERE s.STOCK_DISPONIBLE < s.STOCK_MINIMO
                    UNION ALL
                    SELECT l.ID_LOG AS ID_REF,
                           'AUDITORIA_CRITICA' AS TIPO,
                           'warning' AS SEVERIDAD,
                           l.ACCION || ' en ' || l.TABLA_AFECTADA AS TITULO,
                           SUBSTR(l.DETALLES, 1, 140) AS MENSAJE,
                           '/auditoria' AS RUTA_DESTINO,
                           TO_CHAR(l.FECHA_HORA, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA,
                           2 AS ORDEN
                    FROM SISTEMACITASMEDICAS.LOG_AUDITORIA l
                    WHERE l.ACCION IN ('DELETE', 'ALERTA STOCK')
                      AND ROWNUM <= 5
                )
                ORDER BY ORDEN ASC, FECHA_HORA DESC
                FETCH FIRST 12 ROWS ONLY;

        ELSIF p_id_entidad = 103 THEN
            -- FARMACEUTICO: Stock crítico + recetas pendientes por dispensar
            OPEN p_cursor FOR
                SELECT ID_REF, TIPO, SEVERIDAD, TITULO, MENSAJE, RUTA_DESTINO, FECHA_HORA
                FROM (
                    SELECT s.ID_MEDICAMENTO AS ID_REF,
                           'STOCK_CRITICO' AS TIPO,
                           'danger' AS SEVERIDAD,
                           'Stock bajo: ' || med.NOMBRE AS TITULO,
                           'Disponibles: ' || s.STOCK_DISPONIBLE || ' uds (mín: ' || s.STOCK_MINIMO || ').' AS MENSAJE,
                           '/farmacia' AS RUTA_DESTINO,
                           TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA,
                           1 AS ORDEN
                    FROM SISTEMACITASMEDICAS.TBL_STOCK_FARMACIA s
                    JOIN SISTEMACITASMEDICAS.TBL_MEDICAMENTOS med ON s.ID_MEDICAMENTO = med.ID_MEDICAMENTO
                    WHERE s.STOCK_DISPONIBLE < s.STOCK_MINIMO
                    UNION ALL
                    SELECT r.ID_RECETA AS ID_REF,
                           'RECETA_PENDIENTE' AS TIPO,
                           'info' AS SEVERIDAD,
                           'Receta #' || r.ID_RECETA || ' por dispensar' AS TITULO,
                           'Paciente: ' || p.NOMBRES || ' ' || p.APELLIDOS || ' (' || p_est.VALOR || ').' AS MENSAJE,
                           '/farmacia' AS RUTA_DESTINO,
                           TO_CHAR(r.FECHA_EMISION, 'YYYY-MM-DD') || 'T08:00:00' AS FECHA_HORA,
                           2 AS ORDEN
                    FROM SISTEMACITASMEDICAS.TBL_RECETAS_MEDICAS r
                    JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON r.ID_ESTADO = p_est.ID_PARAMETRO
                    JOIN SISTEMACITASMEDICAS.TBL_HISTORIAS_CLINICAS h ON r.ID_HISTORIA = h.ID_HISTORIA
                    JOIN SISTEMACITASMEDICAS.TBL_CITAS c ON h.ID_CITA = c.ID_CITA
                    JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE
                    WHERE r.ID_ESTADO IN (601, 602)
                )
                ORDER BY ORDEN ASC, ID_REF DESC
                FETCH FIRST 12 ROWS ONLY;

        ELSIF p_id_entidad = 102 THEN
            -- MEDICO: Próximas citas asignadas (Programadas o Confirmadas)
            OPEN p_cursor FOR
                SELECT c.ID_CITA AS ID_REF,
                       'CITA_PROXIMA' AS TIPO,
                       CASE WHEN c.ID_ESTADO = 502 THEN 'info' ELSE 'warning' END AS SEVERIDAD,
                       'Cita #' || c.ID_CITA || ' — ' || p.NOMBRES || ' ' || p.APELLIDOS AS TITULO,
                       TO_CHAR(c.FECHA_HORA_INICIO, 'DD/MM/YYYY HH24:MI') || ' (' || p_est.VALOR || ')' AS MENSAJE,
                       '/gestion' AS RUTA_DESTINO,
                       TO_CHAR(c.FECHA_HORA_INICIO, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA
                FROM SISTEMACITASMEDICAS.TBL_CITAS c
                JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE
                JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON c.ID_ESTADO = p_est.ID_PARAMETRO
                WHERE c.ID_MEDICO = p_id_perfil
                  AND c.ID_ESTADO IN (501, 502)
                ORDER BY c.FECHA_HORA_INICIO ASC
                FETCH FIRST 10 ROWS ONLY;

        ELSIF p_id_entidad = 105 THEN
            -- RECEPCIONISTA: Citas programadas sin confirmar
            OPEN p_cursor FOR
                SELECT c.ID_CITA AS ID_REF,
                       'CITA_SIN_CONFIRMAR' AS TIPO,
                       'warning' AS SEVERIDAD,
                       'Cita #' || c.ID_CITA || ' sin confirmar' AS TITULO,
                       p.NOMBRES || ' ' || p.APELLIDOS || ' con Dr(a). ' || m.NOMBRES || ' ' || m.APELLIDOS AS MENSAJE,
                       '/gestion' AS RUTA_DESTINO,
                       TO_CHAR(c.FECHA_HORA_INICIO, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA
                FROM SISTEMACITASMEDICAS.TBL_CITAS c
                JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE
                JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON c.ID_MEDICO = m.ID_MEDICO
                WHERE c.ID_ESTADO = 501
                ORDER BY c.FECHA_HORA_INICIO ASC
                FETCH FIRST 10 ROWS ONLY;

        ELSE
            -- PACIENTE: Sus citas activas + recetas listas en farmacia
            OPEN p_cursor FOR
                SELECT ID_REF, TIPO, SEVERIDAD, TITULO, MENSAJE, RUTA_DESTINO, FECHA_HORA
                FROM (
                    SELECT c.ID_CITA AS ID_REF,
                           'CITA_PROXIMA' AS TIPO,
                           CASE WHEN c.ID_ESTADO = 502 THEN 'info' ELSE 'warning' END AS SEVERIDAD,
                           'Cita #' || c.ID_CITA || ' (' || p_est.VALOR || ')' AS TITULO,
                           'Dr(a). ' || m.NOMBRES || ' ' || m.APELLIDOS || ' — ' || TO_CHAR(c.FECHA_HORA_INICIO, 'DD/MM HH24:MI') AS MENSAJE,
                           '/gestion' AS RUTA_DESTINO,
                           TO_CHAR(c.FECHA_HORA_INICIO, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA,
                           1 AS ORDEN
                    FROM SISTEMACITASMEDICAS.TBL_CITAS c
                    JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON c.ID_MEDICO = m.ID_MEDICO
                    JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON c.ID_ESTADO = p_est.ID_PARAMETRO
                    WHERE c.ID_PACIENTE = p_id_perfil
                      AND c.ID_ESTADO IN (501, 502)
                    UNION ALL
                    SELECT r.ID_RECETA AS ID_REF,
                           'RECETA_PENDIENTE' AS TIPO,
                           'info' AS SEVERIDAD,
                           'Receta #' || r.ID_RECETA || ' lista en farmacia' AS TITULO,
                           'Estado: ' || p_est.VALOR || ' · Emisión ' || TO_CHAR(r.FECHA_EMISION, 'DD/MM/YYYY') AS MENSAJE,
                           '/farmacia' AS RUTA_DESTINO,
                           TO_CHAR(r.FECHA_EMISION, 'YYYY-MM-DD') || 'T08:00:00' AS FECHA_HORA,
                           2 AS ORDEN
                    FROM SISTEMACITASMEDICAS.TBL_RECETAS_MEDICAS r
                    JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON r.ID_ESTADO = p_est.ID_PARAMETRO
                    JOIN SISTEMACITASMEDICAS.TBL_HISTORIAS_CLINICAS h ON r.ID_HISTORIA = h.ID_HISTORIA
                    JOIN SISTEMACITASMEDICAS.TBL_CITAS c ON h.ID_CITA = c.ID_CITA
                    WHERE c.ID_PACIENTE = p_id_perfil
                      AND r.ID_ESTADO IN (601, 602)
                )
                ORDER BY ORDEN ASC, FECHA_HORA ASC
                FETCH FIRST 10 ROWS ONLY;
        END IF;
    END prc_obtener_notificaciones;

END PKG_NOTIFICACIONES;
/
