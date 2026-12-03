-- =============================================================================
-- 12_ajustes_agendas_y_alertas.sql
-- 1. TRG_ALERTA_STOCK: incluye el nombre real del medicamento sin duplicar "URGENTE:"
-- 2. PKG_CITAS: valida duración mínima de 90 min al crear bloque de agenda,
--    formatea horarios disponibles en ISO-8601 y optimiza filtro de fecha sin TRUNC()
-- =============================================================================

SET DEFINE OFF;
SET SQLBLANKLINES ON;

-- -----------------------------------------------------------------------------
-- 1. Trigger de alerta de stock con nombre del medicamento
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER SISTEMACITASMEDICAS.TRG_ALERTA_STOCK
AFTER UPDATE OF stock_disponible ON SISTEMACITASMEDICAS.tbl_stock_farmacia
FOR EACH ROW
DECLARE
    v_log_id     NUMBER;
    v_nombre_med VARCHAR2(150);
BEGIN
    IF :NEW.stock_disponible < :NEW.stock_minimo THEN
        BEGIN
            SELECT nombre INTO v_nombre_med
            FROM SISTEMACITASMEDICAS.tbl_medicamentos
            WHERE id_medicamento = :NEW.id_medicamento;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                v_nombre_med := 'Medicamento #' || :NEW.id_medicamento;
        END;

        SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.log_auditoria (
            id_log, usuario_oracle, accion, tabla_afectada, detalles, fecha_hora
        ) VALUES (
            v_log_id,
            NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
            'ALERTA STOCK',
            'TBL_STOCK_FARMACIA',
            v_nombre_med || ' alcanzó el stock mínimo. Quedan ' || :NEW.stock_disponible || ' unidades (Mínimo: ' || :NEW.stock_minimo || ').',
            SYSTIMESTAMP
        );
    END IF;
END;
/

-- -----------------------------------------------------------------------------
-- 2. PKG_CITAS: duración mínima 90 min en agenda y formato ISO en horarios
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE BODY SISTEMACITASMEDICAS.PKG_CITAS AS

    EXC_MEDICO_OCUPADO   EXCEPTION;
    PRAGMA EXCEPTION_INIT(EXC_MEDICO_OCUPADO, -20001);

    EXC_FUERA_DE_AGENDA  EXCEPTION;
    PRAGMA EXCEPTION_INIT(EXC_FUERA_DE_AGENDA, -20002);

    EXC_LOCK_TIMEOUT     EXCEPTION;
    PRAGMA EXCEPTION_INIT(EXC_LOCK_TIMEOUT, -30006);

    PROCEDURE prc_reservar_cita(
        p_id_paciente       IN NUMBER,
        p_id_medico         IN NUMBER,
        p_fecha_hora_inicio IN TIMESTAMP,
        p_fecha_hora_fin    IN TIMESTAMP DEFAULT NULL
    ) IS
        v_fin           TIMESTAMP(6);
        v_medico_lock   NUMBER(6);
        v_id_agenda     NUMBER(8);
        v_solapamientos NUMBER;
        v_id_cita       NUMBER(8);
    BEGIN
        v_fin := NVL(p_fecha_hora_fin, p_fecha_hora_inicio + INTERVAL '90' MINUTE);

        IF v_fin <= p_fecha_hora_inicio THEN
            RAISE_APPLICATION_ERROR(-20004, 'ERROR: La hora de fin debe ser posterior a la hora de inicio.');
        END IF;

        BEGIN
            SELECT id_medico INTO v_medico_lock
            FROM SISTEMACITASMEDICAS.tbl_medicos
            WHERE id_medico = p_id_medico
            FOR UPDATE WAIT 3;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20003, 'ERROR: El médico especificado no existe.');
        END;

        BEGIN
            SELECT id_agenda INTO v_id_agenda
            FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
            WHERE id_medico = p_id_medico
              AND id_estado IN (401, 402)
              AND fecha_hora_inicio <= p_fecha_hora_inicio
              AND fecha_hora_fin    >= v_fin
            FETCH FIRST 1 ROWS ONLY;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE EXC_FUERA_DE_AGENDA;
        END;

        SELECT COUNT(*) INTO v_solapamientos
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_medico = p_id_medico
          AND id_estado NOT IN (504, 505)
          AND p_fecha_hora_inicio < fecha_hora_fin
          AND v_fin               > fecha_hora_inicio;

        IF v_solapamientos > 0 THEN
            RAISE EXC_MEDICO_OCUPADO;
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_CITAS.NEXTVAL INTO v_id_cita FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_citas (
            id_cita, id_paciente, id_agenda, id_estado,
            fecha_registro, id_medico, fecha_hora_inicio, fecha_hora_fin
        ) VALUES (
            v_id_cita, p_id_paciente, v_id_agenda, 501,
            SYSDATE, p_id_medico, p_fecha_hora_inicio, v_fin
        );

        COMMIT;
    EXCEPTION
        WHEN EXC_MEDICO_OCUPADO THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20001, 'ERROR: El médico ya tiene una cita programada en esa franja horaria.');
        WHEN EXC_FUERA_DE_AGENDA THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20002, 'ERROR: El horario solicitado está fuera de los bloques disponibles del médico.');
        WHEN EXC_LOCK_TIMEOUT THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20001, 'ERROR: Otra sesión está agendando con este médico en este momento. Intente nuevamente.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_reservar_cita;

    PROCEDURE prc_cancelar_cita(
        p_id_cita IN NUMBER
    ) IS
        v_id_agenda     NUMBER(8);
        v_estado_actual NUMBER(6);
    BEGIN
        SELECT id_agenda, id_estado
        INTO v_id_agenda, v_estado_actual
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_cita = p_id_cita
        FOR UPDATE WAIT 3;

        IF v_estado_actual = 504 THEN
            RAISE_APPLICATION_ERROR(-20005, 'ERROR: La cita ' || p_id_cita || ' ya se encuentra cancelada.');
        ELSIF v_estado_actual = 503 THEN
            RAISE_APPLICATION_ERROR(-20006, 'ERROR: No se puede cancelar una cita que ya fue atendida.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.tbl_citas
        SET id_estado = 504
        WHERE id_cita = p_id_cita;

        IF v_id_agenda IS NOT NULL THEN
            UPDATE SISTEMACITASMEDICAS.tbl_agendas_medicos
            SET id_estado = 401
            WHERE id_agenda = v_id_agenda
              AND id_estado = 402;
        END IF;

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20007, 'ERROR: No existe la cita ' || p_id_cita || '.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_cancelar_cita;

    PROCEDURE prc_confirmar_cita(
        p_id_cita IN NUMBER
    ) IS
        v_estado_actual NUMBER(6);
    BEGIN
        SELECT id_estado INTO v_estado_actual
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_cita = p_id_cita
        FOR UPDATE WAIT 3;

        IF v_estado_actual <> 501 THEN
            RAISE_APPLICATION_ERROR(-20043, 'ERROR: Solo se pueden confirmar citas en estado Programada.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.tbl_citas
        SET id_estado = 502
        WHERE id_cita = p_id_cita;

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20007, 'ERROR: No existe la cita ' || p_id_cita || '.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_confirmar_cita;

    PROCEDURE prc_marcar_no_asistio(
        p_id_cita IN NUMBER
    ) IS
        v_id_agenda     NUMBER(8);
        v_estado_actual NUMBER(6);
    BEGIN
        SELECT id_agenda, id_estado
        INTO v_id_agenda, v_estado_actual
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_cita = p_id_cita
        FOR UPDATE WAIT 3;

        IF v_estado_actual NOT IN (501, 502) THEN
            RAISE_APPLICATION_ERROR(-20044, 'ERROR: Solo se puede marcar inasistencia sobre citas Programadas o Confirmadas.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.tbl_citas
        SET id_estado = 505
        WHERE id_cita = p_id_cita;

        IF v_id_agenda IS NOT NULL THEN
            UPDATE SISTEMACITASMEDICAS.tbl_agendas_medicos
            SET id_estado = 401
            WHERE id_agenda = v_id_agenda
              AND id_estado = 402;
        END IF;

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20007, 'ERROR: No existe la cita ' || p_id_cita || '.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_marcar_no_asistio;

    PROCEDURE prc_cancelacion_masiva(
        p_id_medico IN NUMBER,
        p_fecha     IN DATE
    ) IS
        TYPE t_ids IS TABLE OF NUMBER;
        v_citas   t_ids;
        v_agendas t_ids;
        v_log_id  NUMBER;
    BEGIN
        SELECT id_cita
        BULK COLLECT INTO v_citas
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_medico = p_id_medico
          AND fecha_hora_inicio >= TRUNC(p_fecha)
          AND fecha_hora_inicio <  TRUNC(p_fecha) + 1
          AND id_estado IN (501, 502);

        SELECT id_agenda
        BULK COLLECT INTO v_agendas
        FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
        WHERE id_medico = p_id_medico
          AND fecha_hora_inicio >= TRUNC(p_fecha)
          AND fecha_hora_inicio <  TRUNC(p_fecha) + 1
          AND id_estado IN (401, 402);

        IF v_citas.COUNT > 0 THEN
            FORALL i IN 1..v_citas.COUNT
                UPDATE SISTEMACITASMEDICAS.tbl_citas
                SET id_estado = 504
                WHERE id_cita = v_citas(i);

            FOR i IN 1..v_citas.COUNT LOOP
                SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;
                INSERT INTO SISTEMACITASMEDICAS.log_auditoria (
                    id_log, usuario_oracle, accion, tabla_afectada, detalles, fecha_hora
                ) VALUES (
                    v_log_id,
                    NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
                    'CANCELACION MASIVA',
                    'TBL_CITAS',
                    'Cita ' || v_citas(i) || ' cancelada masivamente por ausencia del médico ' || p_id_medico,
                    SYSTIMESTAMP
                );
            END LOOP;
        END IF;

        IF v_agendas.COUNT > 0 THEN
            FORALL i IN 1..v_agendas.COUNT
                UPDATE SISTEMACITASMEDICAS.tbl_agendas_medicos
                SET id_estado = 403
                WHERE id_agenda = v_agendas(i);
        END IF;

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_cancelacion_masiva;

    PROCEDURE prc_crear_bloque_agenda(
        p_id_medico         IN  NUMBER,
        p_fecha_hora_inicio IN  TIMESTAMP,
        p_fecha_hora_fin    IN  TIMESTAMP,
        p_id_agenda         OUT NUMBER
    ) IS
        v_cnt NUMBER;
    BEGIN
        IF p_fecha_hora_inicio IS NULL OR p_fecha_hora_fin IS NULL OR p_fecha_hora_fin <= p_fecha_hora_inicio THEN
            RAISE_APPLICATION_ERROR(-20004, 'ERROR: La hora de fin del bloque debe ser posterior a la hora de inicio.');
        END IF;

        IF p_fecha_hora_fin < p_fecha_hora_inicio + INTERVAL '90' MINUTE THEN
            RAISE_APPLICATION_ERROR(-20008, 'ERROR: Un bloque de atención debe durar al menos 90 minutos (1 hora y 30 minutos) para completar una cita.');
        END IF;

        SELECT COUNT(*) INTO v_cnt FROM SISTEMACITASMEDICAS.tbl_medicos WHERE id_medico = p_id_medico;
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20003, 'ERROR: El médico especificado no existe.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
        WHERE id_medico = p_id_medico
          AND id_estado IN (401, 402)
          AND p_fecha_hora_inicio < fecha_hora_fin
          AND p_fecha_hora_fin    > fecha_hora_inicio;

        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20041, 'ERROR: El bloque se solapa con otro bloque de agenda activo del médico.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_AGENDAS_MEDICOS.NEXTVAL INTO p_id_agenda FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_agendas_medicos (
            id_agenda, id_medico, id_estado, fecha_hora_inicio, fecha_hora_fin
        ) VALUES (
            p_id_agenda, p_id_medico, 401, p_fecha_hora_inicio, p_fecha_hora_fin
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_crear_bloque_agenda;

    PROCEDURE prc_cancelar_bloque_agenda(
        p_id_agenda IN NUMBER,
        p_id_medico IN NUMBER DEFAULT NULL
    ) IS
        v_medico_bloque NUMBER;
        v_estado_bloque NUMBER;
        v_citas_activas NUMBER;
    BEGIN
        BEGIN
            SELECT id_medico, id_estado
            INTO v_medico_bloque, v_estado_bloque
            FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
            WHERE id_agenda = p_id_agenda
            FOR UPDATE WAIT 3;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20009, 'ERROR: No existe el bloque de agenda ' || p_id_agenda || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_bloque <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: No tiene permisos para cancelar bloques de otro médico.');
        END IF;

        IF v_estado_bloque NOT IN (401, 402) THEN
            RAISE_APPLICATION_ERROR(-20042, 'ERROR: El bloque de agenda ya no está activo.');
        END IF;

        SELECT COUNT(*) INTO v_citas_activas
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_agenda = p_id_agenda
          AND id_estado IN (501, 502);

        IF v_citas_activas > 0 THEN
            RAISE_APPLICATION_ERROR(-20042, 'ERROR: El bloque tiene ' || v_citas_activas || ' cita(s) activa(s). Cancele las citas primero o use cancelación masiva.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.tbl_agendas_medicos
        SET id_estado = 403
        WHERE id_agenda = p_id_agenda;

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_cancelar_bloque_agenda;

    PROCEDURE prc_calcular_cupos_bloque(
        p_id_agenda         IN  NUMBER,
        p_duracion_min      IN  NUMBER DEFAULT 90,
        p_total_cupos       OUT NUMBER,
        p_cupos_disponibles OUT NUMBER
    ) IS
        v_id_medico       NUMBER(6);
        v_estado          NUMBER(6);
        v_inicio          TIMESTAMP(6);
        v_fin             TIMESTAMP(6);
        v_intervalo       INTERVAL DAY TO SECOND;
        v_minutos_totales NUMBER;
        v_slot_ini        TIMESTAMP(6);
        v_slot_fin        TIMESTAMP(6);
        v_ocupado         NUMBER;
    BEGIN
        IF p_duracion_min <= 0 THEN
            RAISE_APPLICATION_ERROR(-20008, 'ERROR: La duración de la cita debe ser mayor a 0 minutos.');
        END IF;

        SELECT id_medico, id_estado, fecha_hora_inicio, fecha_hora_fin
        INTO v_id_medico, v_estado, v_inicio, v_fin
        FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
        WHERE id_agenda = p_id_agenda;

        IF v_estado NOT IN (401, 402) THEN
            p_total_cupos       := 0;
            p_cupos_disponibles := 0;
            RETURN;
        END IF;

        v_intervalo := v_fin - v_inicio;
        v_minutos_totales :=
            EXTRACT(DAY    FROM v_intervalo) * 1440 +
            EXTRACT(HOUR   FROM v_intervalo) * 60 +
            EXTRACT(MINUTE FROM v_intervalo);

        p_total_cupos       := TRUNC(v_minutos_totales / p_duracion_min);
        p_cupos_disponibles := 0;

        v_slot_ini := v_inicio;
        WHILE v_slot_ini + NUMTODSINTERVAL(p_duracion_min, 'MINUTE') <= v_fin LOOP
            v_slot_fin := v_slot_ini + NUMTODSINTERVAL(p_duracion_min, 'MINUTE');

            SELECT COUNT(*) INTO v_ocupado
            FROM SISTEMACITASMEDICAS.tbl_citas
            WHERE id_medico = v_id_medico
              AND id_estado NOT IN (504, 505)
              AND v_slot_ini < fecha_hora_fin
              AND v_slot_fin > fecha_hora_inicio;

            IF v_ocupado = 0 THEN
                p_cupos_disponibles := p_cupos_disponibles + 1;
            END IF;

            v_slot_ini := v_slot_fin;
        END LOOP;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(-20009, 'ERROR: No existe el bloque de agenda ' || p_id_agenda || '.');
    END prc_calcular_cupos_bloque;

    PROCEDURE prc_obtener_horarios_disponibles(
        p_id_medico    IN  NUMBER,
        p_fecha        IN  DATE,
        p_duracion_min IN  NUMBER DEFAULT 90,
        p_cursor       OUT SYS_REFCURSOR
    ) IS
    BEGIN
        IF p_duracion_min <= 0 THEN
            RAISE_APPLICATION_ERROR(-20008, 'ERROR: La duración de la cita debe ser mayor a 0 minutos.');
        END IF;

        OPEN p_cursor FOR
            WITH bloques AS (
                SELECT id_agenda, id_medico, fecha_hora_inicio, fecha_hora_fin
                FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
                WHERE id_medico = p_id_medico
                  AND fecha_hora_inicio >= TRUNC(p_fecha)
                  AND fecha_hora_inicio <  TRUNC(p_fecha) + 1
                  AND id_estado IN (401, 402)
            ),
            franjas (id_agenda, id_medico, slot_inicio, slot_fin, limite_fin) AS (
                SELECT
                    b.id_agenda,
                    b.id_medico,
                    b.fecha_hora_inicio,
                    CAST(b.fecha_hora_inicio + NUMTODSINTERVAL(p_duracion_min, 'MINUTE') AS TIMESTAMP(6)),
                    b.fecha_hora_fin
                FROM bloques b
                WHERE b.fecha_hora_inicio + NUMTODSINTERVAL(p_duracion_min, 'MINUTE') <= b.fecha_hora_fin
                UNION ALL
                SELECT
                    f.id_agenda,
                    f.id_medico,
                    f.slot_fin,
                    CAST(f.slot_fin + NUMTODSINTERVAL(p_duracion_min, 'MINUTE') AS TIMESTAMP(6)),
                    f.limite_fin
                FROM franjas f
                WHERE f.slot_fin + NUMTODSINTERVAL(p_duracion_min, 'MINUTE') <= f.limite_fin
            )
            SELECT
                f.id_agenda,
                TO_CHAR(f.slot_inicio, 'YYYY-MM-DD"T"HH24:MI:SS') AS fecha_hora_inicio,
                TO_CHAR(f.slot_fin, 'YYYY-MM-DD"T"HH24:MI:SS')    AS fecha_hora_fin,
                TO_CHAR(f.slot_inicio, 'HH24:MI') || ' - ' || TO_CHAR(f.slot_fin, 'HH24:MI') AS etiqueta_desplegable
            FROM franjas f
            WHERE NOT EXISTS (
                SELECT 1
                FROM SISTEMACITASMEDICAS.tbl_citas c
                WHERE c.id_medico = f.id_medico
                  AND c.id_estado NOT IN (504, 505)
                  AND f.slot_inicio < c.fecha_hora_fin
                  AND f.slot_fin    > c.fecha_hora_inicio
            )
            ORDER BY f.slot_inicio;
    END prc_obtener_horarios_disponibles;

END PKG_CITAS;
/
