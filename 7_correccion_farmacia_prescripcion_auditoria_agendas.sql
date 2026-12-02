-- ============================================================================
-- 7_correccion_farmacia_prescripcion_auditoria_agendas.sql
-- Corrección integral de:
--   1. Secuencias faltantes + triggers con SEQ_LOG_AUDITORIA
--   2. PKG_FARMACIA (dispensación real sobre detalle existente + prescripción + restock)
--   3. PKG_HISTORIA (actualización auditada + emisión de incapacidades)
--   4. PKG_CITAS (crear/cancelar bloques de agenda + confirmar cita + no asistió)
--   5. TRG_VALIDAR_CITA_HISTORIA (código de error único -20012)
-- ============================================================================
-- Ejecutar conectado como SISTEMACITASMEDICAS.
-- ============================================================================

SET SERVEROUTPUT ON;

-- ----------------------------------------------------------------------------
-- 1. Crear secuencias faltantes para tablas transaccionales
-- ----------------------------------------------------------------------------
DECLARE
    PROCEDURE crear_seq_si_no_existe(p_seq_name VARCHAR2, p_table_name VARCHAR2, p_pk_col VARCHAR2) IS
        v_cnt NUMBER;
        v_max NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_cnt FROM USER_SEQUENCES WHERE SEQUENCE_NAME = UPPER(p_seq_name);
        IF v_cnt = 0 THEN
            EXECUTE IMMEDIATE 'SELECT NVL(MAX(' || p_pk_col || '), 0) + 1 FROM SISTEMACITASMEDICAS.' || p_table_name INTO v_max;
            EXECUTE IMMEDIATE 'CREATE SEQUENCE SISTEMACITASMEDICAS.' || p_seq_name || ' START WITH ' || v_max || ' INCREMENT BY 1 NOCACHE';
        END IF;
    END;
BEGIN
    crear_seq_si_no_existe('SEQ_TBL_AGENDAS_MEDICOS',    'TBL_AGENDAS_MEDICOS',    'ID_AGENDA');
    crear_seq_si_no_existe('SEQ_TBL_CITAS',              'TBL_CITAS',              'ID_CITA');
    crear_seq_si_no_existe('SEQ_TBL_HISTORIAS_CLINICAS', 'TBL_HISTORIAS_CLINICAS', 'ID_HISTORIA');
    crear_seq_si_no_existe('SEQ_TBL_INCAPACIDADES',      'TBL_INCAPACIDADES',      'ID_INCAPACIDAD');
    crear_seq_si_no_existe('SEQ_TBL_RECETAS_MEDICAS',    'TBL_RECETAS_MEDICAS',    'ID_RECETA');
    crear_seq_si_no_existe('SEQ_TBL_DETALLES_RECETAS',   'TBL_DETALLES_RECETAS',   'ID_DETALLE');
END;
/

-- ----------------------------------------------------------------------------
-- 2. Actualizar Triggers para usar SEQ_LOG_AUDITORIA y código único -20012
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER SISTEMACITASMEDICAS.TRG_ALERTA_STOCK
AFTER UPDATE OF stock_disponible ON SISTEMACITASMEDICAS.tbl_stock_farmacia
FOR EACH ROW
DECLARE
    v_log_id NUMBER;
BEGIN
    IF :NEW.stock_disponible < :NEW.stock_minimo THEN
        SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.log_auditoria (
            id_log, usuario_oracle, accion, tabla_afectada, detalles, fecha_hora
        ) VALUES (
            v_log_id,
            NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
            'ALERTA STOCK',
            'TBL_STOCK_FARMACIA',
            'URGENTE: Medicamento ' || :NEW.id_medicamento || ' por debajo del stock mínimo. Quedan ' || :NEW.stock_disponible || ' unidades (Mínimo: ' || :NEW.stock_minimo || ').',
            SYSTIMESTAMP
        );
    END IF;
END;
/

CREATE OR REPLACE TRIGGER SISTEMACITASMEDICAS.TRG_AUDIT_HISTORIA
AFTER UPDATE OR DELETE ON SISTEMACITASMEDICAS.tbl_historias_clinicas
FOR EACH ROW
DECLARE
    v_accion  VARCHAR2(20);
    v_detalle VARCHAR2(4000);
    v_log_id  NUMBER;
BEGIN
    IF UPDATING THEN
        v_accion := 'UPDATE';
        v_detalle := 'Historia #' || :OLD.id_historia || ' modificada. Diagnóstico antes: ' || :OLD.diagnostico || ' | Ahora: ' || :NEW.diagnostico;
    ELSIF DELETING THEN
        v_accion := 'DELETE';
        v_detalle := 'Historia #' || :OLD.id_historia || ' eliminada. Diagnóstico previo: ' || :OLD.diagnostico;
    END IF;

    SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;

    INSERT INTO SISTEMACITASMEDICAS.log_auditoria (
        id_log, usuario_oracle, accion, tabla_afectada, detalles, fecha_hora
    ) VALUES (
        v_log_id,
        NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
        v_accion,
        'TBL_HISTORIAS_CLINICAS',
        SUBSTR(v_detalle, 1, 4000),
        SYSTIMESTAMP
    );
END;
/

CREATE OR REPLACE TRIGGER SISTEMACITASMEDICAS.TRG_VALIDAR_CITA_HISTORIA
BEFORE INSERT ON SISTEMACITASMEDICAS.tbl_historias_clinicas
FOR EACH ROW
DECLARE
    v_estado_cita NUMBER;
BEGIN
    SELECT id_estado INTO v_estado_cita
    FROM SISTEMACITASMEDICAS.tbl_citas
    WHERE id_cita = :NEW.id_cita;

    IF v_estado_cita NOT IN (501, 502) THEN
        RAISE_APPLICATION_ERROR(-20012, 'ERROR: La cita no está en estado válido (Programada/Confirmada) para atención.');
    END IF;
END;
/

-- ----------------------------------------------------------------------------
-- 3. Paquete PKG_FARMACIA: Prescripción (HU05) + Dispensación real + Restock
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_FARMACIA AS

    -- HU05: Dispensar medicamento sobre detalle pendiente existente
    PROCEDURE prc_dispensar_medicamento(
        p_id_receta       IN NUMBER,
        p_id_medicamento  IN NUMBER,
        p_cantidad        IN NUMBER,
        p_id_farmaceutico IN NUMBER DEFAULT NULL
    );

    -- HU05: Crear cabecera de receta médica asociada a una historia clínica
    PROCEDURE prc_crear_receta(
        p_id_historia IN  NUMBER,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_id_receta   OUT NUMBER
    );

    -- HU05: Agregar medicamento formulado a la receta (estado 701 Pendiente)
    PROCEDURE prc_agregar_detalle_receta(
        p_id_receta       IN  NUMBER,
        p_id_medicamento  IN  NUMBER,
        p_cantidad        IN  NUMBER,
        p_descripcion_uso IN  VARCHAR2 DEFAULT NULL,
        p_id_detalle      OUT NUMBER
    );

    -- Reabastecer stock de farmacia (incrementar inventario)
    PROCEDURE prc_reabastecer_stock(
        p_id_medicamento IN NUMBER,
        p_cantidad       IN NUMBER
    );

END PKG_FARMACIA;
/

CREATE OR REPLACE PACKAGE BODY SISTEMACITASMEDICAS.PKG_FARMACIA AS

    EXC_STOCK_INSUFICIENTE EXCEPTION;
    PRAGMA EXCEPTION_INIT(EXC_STOCK_INSUFICIENTE, -20003);

    PROCEDURE prc_dispensar_medicamento(
        p_id_receta       IN NUMBER,
        p_id_medicamento  IN NUMBER,
        p_cantidad        IN NUMBER,
        p_id_farmaceutico IN NUMBER DEFAULT NULL
    ) IS
        v_estado_receta      NUMBER;
        v_id_detalle         NUMBER;
        v_estado_detalle     NUMBER;
        v_cantidad_pendiente NUMBER;
        v_nueva_pendiente    NUMBER;
        v_stock_actual       NUMBER;
        v_pendientes_receta  NUMBER;
    BEGIN
        IF p_cantidad IS NULL OR p_cantidad <= 0 THEN
            RAISE_APPLICATION_ERROR(-20031, 'ERROR: La cantidad a dispensar debe ser mayor a cero.');
        END IF;

        -- 1. Bloquear y validar cabecera de receta
        BEGIN
            SELECT id_estado INTO v_estado_receta
            FROM SISTEMACITASMEDICAS.tbl_recetas_medicas
            WHERE id_receta = p_id_receta
            FOR UPDATE WAIT 3;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20032, 'ERROR: No existe la receta #' || p_id_receta || '.');
        END;

        IF v_estado_receta = 603 THEN
            RAISE_APPLICATION_ERROR(-20033, 'ERROR: La receta #' || p_id_receta || ' ya fue dispensada en su totalidad.');
        ELSIF v_estado_receta = 604 THEN
            RAISE_APPLICATION_ERROR(-20033, 'ERROR: La receta #' || p_id_receta || ' se encuentra anulada.');
        END IF;

        -- 2. Bloquear y validar el detalle específico de ese medicamento en la receta
        BEGIN
            SELECT id_detalle, id_estado, cantidad_pendiente
            INTO v_id_detalle, v_estado_detalle, v_cantidad_pendiente
            FROM SISTEMACITASMEDICAS.tbl_detalles_recetas
            WHERE id_receta = p_id_receta
              AND id_medicamento = p_id_medicamento
            FOR UPDATE WAIT 3;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20034, 'ERROR: El medicamento especificado no hace parte de la receta #' || p_id_receta || '.');
        END;

        IF v_estado_detalle = 704 THEN
            RAISE_APPLICATION_ERROR(-20033, 'ERROR: El ítem de receta se encuentra anulado.');
        END IF;

        IF v_cantidad_pendiente <= 0 OR v_estado_detalle = 703 THEN
            RAISE_APPLICATION_ERROR(-20035, 'ERROR: Este medicamento ya fue dispensado completamente en la receta.');
        END IF;

        IF p_cantidad > v_cantidad_pendiente THEN
            RAISE_APPLICATION_ERROR(-20035, 'ERROR: La cantidad solicitada (' || p_cantidad || ') supera la cantidad pendiente (' || v_cantidad_pendiente || ').');
        END IF;

        -- 3. Bloqueo pesimista del inventario y validación de stock
        BEGIN
            SELECT stock_disponible INTO v_stock_actual
            FROM SISTEMACITASMEDICAS.tbl_stock_farmacia
            WHERE id_medicamento = p_id_medicamento
            FOR UPDATE WAIT 3;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20038, 'ERROR: No existe registro de inventario para el medicamento.');
        END;

        IF v_stock_actual < p_cantidad THEN
            RAISE EXC_STOCK_INSUFICIENTE;
        END IF;

        -- 4. Descontar inventario (dispara TRG_ALERTA_STOCK si cae bajo mínimo)
        UPDATE SISTEMACITASMEDICAS.tbl_stock_farmacia
        SET stock_disponible = stock_disponible - p_cantidad
        WHERE id_medicamento = p_id_medicamento;

        -- 5. Actualizar detalle existente (702 Parcial o 703 Dispensado)
        v_nueva_pendiente := v_cantidad_pendiente - p_cantidad;

        UPDATE SISTEMACITASMEDICAS.tbl_detalles_recetas
        SET cantidad_pendiente = v_nueva_pendiente,
            id_farmaceutico    = NVL(p_id_farmaceutico, id_farmaceutico),
            id_estado          = CASE WHEN v_nueva_pendiente = 0 THEN 703 ELSE 702 END
        WHERE id_detalle = v_id_detalle;

        -- 6. Recalcular estado global de la receta (602 Parcial o 603 Dispensada)
        SELECT COUNT(*) INTO v_pendientes_receta
        FROM SISTEMACITASMEDICAS.tbl_detalles_recetas
        WHERE id_receta = p_id_receta
          AND id_estado IN (701, 702);

        UPDATE SISTEMACITASMEDICAS.tbl_recetas_medicas
        SET id_estado = CASE WHEN v_pendientes_receta = 0 THEN 603 ELSE 602 END
        WHERE id_receta = p_id_receta;

        COMMIT;
    EXCEPTION
        WHEN EXC_STOCK_INSUFICIENTE THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20003, 'ERROR: No hay stock suficiente para dispensar la cantidad solicitada.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_dispensar_medicamento;

    PROCEDURE prc_crear_receta(
        p_id_historia IN  NUMBER,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_id_receta   OUT NUMBER
    ) IS
        v_medico_cita NUMBER;
    BEGIN
        BEGIN
            SELECT c.id_medico INTO v_medico_cita
            FROM SISTEMACITASMEDICAS.tbl_historias_clinicas h
            JOIN SISTEMACITASMEDICAS.tbl_citas c ON h.id_cita = c.id_cita
            WHERE h.id_historia = p_id_historia;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20036, 'ERROR: No existe la historia clínica #' || p_id_historia || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_cita <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el médico titular de la consulta puede emitir recetas para esta historia.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_RECETAS_MEDICAS.NEXTVAL INTO p_id_receta FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_recetas_medicas (
            id_receta, id_historia, id_estado, fecha_emision
        ) VALUES (
            p_id_receta, p_id_historia, 601, SYSDATE
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_crear_receta;

    PROCEDURE prc_agregar_detalle_receta(
        p_id_receta       IN  NUMBER,
        p_id_medicamento  IN  NUMBER,
        p_cantidad        IN  NUMBER,
        p_descripcion_uso IN  VARCHAR2 DEFAULT NULL,
        p_id_detalle      OUT NUMBER
    ) IS
        v_estado_receta NUMBER;
        v_cnt           NUMBER;
    BEGIN
        IF p_cantidad IS NULL OR p_cantidad <= 0 THEN
            RAISE_APPLICATION_ERROR(-20031, 'ERROR: La cantidad formulada debe ser mayor a cero.');
        END IF;

        BEGIN
            SELECT id_estado INTO v_estado_receta
            FROM SISTEMACITASMEDICAS.tbl_recetas_medicas
            WHERE id_receta = p_id_receta;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20032, 'ERROR: No existe la receta #' || p_id_receta || '.');
        END;

        IF v_estado_receta NOT IN (601, 602) THEN
            RAISE_APPLICATION_ERROR(-20033, 'ERROR: No se pueden agregar medicamentos a una receta ya dispensada o anulada.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.tbl_medicamentos
        WHERE id_medicamento = p_id_medicamento;
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20038, 'ERROR: El medicamento especificado no existe.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.tbl_detalles_recetas
        WHERE id_receta = p_id_receta AND id_medicamento = p_id_medicamento;
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20039, 'ERROR: El medicamento ya fue agregado a esta receta.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_DETALLES_RECETAS.NEXTVAL INTO p_id_detalle FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_detalles_recetas (
            id_detalle, id_receta, id_medicamento, id_farmaceutico,
            id_estado, cantidad, cantidad_pendiente, descripcion_uso
        ) VALUES (
            p_id_detalle, p_id_receta, p_id_medicamento, NULL,
            701, p_cantidad, p_cantidad, TRIM(p_descripcion_uso)
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_agregar_detalle_receta;

    PROCEDURE prc_reabastecer_stock(
        p_id_medicamento IN NUMBER,
        p_cantidad       IN NUMBER
    ) IS
        v_log_id NUMBER;
    BEGIN
        IF p_cantidad IS NULL OR p_cantidad <= 0 THEN
            RAISE_APPLICATION_ERROR(-20031, 'ERROR: La cantidad a ingresar al inventario debe ser mayor a cero.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.tbl_stock_farmacia
        SET stock_disponible = stock_disponible + p_cantidad
        WHERE id_medicamento = p_id_medicamento;

        IF SQL%ROWCOUNT = 0 THEN
            RAISE_APPLICATION_ERROR(-20038, 'ERROR: No existe inventario para el medicamento especificado.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;
        INSERT INTO SISTEMACITASMEDICAS.log_auditoria (
            id_log, usuario_oracle, accion, tabla_afectada, detalles, fecha_hora
        ) VALUES (
            v_log_id,
            NVL(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'), USER),
            'REABASTECIMIENTO',
            'TBL_STOCK_FARMACIA',
            'Ingreso de ' || p_cantidad || ' unidades al medicamento ' || p_id_medicamento,
            SYSTIMESTAMP
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_reabastecer_stock;

END PKG_FARMACIA;
/

-- ----------------------------------------------------------------------------
-- 4. Paquete PKG_HISTORIA: Registro, Actualización auditada e Incapacidades
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_HISTORIA AS

    PROCEDURE prc_registrar_consulta(
        p_id_cita     IN NUMBER,
        p_diagnostico IN VARCHAR2,
        p_notas       IN VARCHAR2
    );

    PROCEDURE prc_actualizar_historia(
        p_id_historia IN NUMBER,
        p_id_medico   IN NUMBER DEFAULT NULL,
        p_diagnostico IN VARCHAR2,
        p_notas       IN VARCHAR2
    );

    PROCEDURE prc_emitir_incapacidad(
        p_id_historia    IN  NUMBER,
        p_id_medico      IN  NUMBER DEFAULT NULL,
        p_fecha_inicio   IN  DATE,
        p_fecha_fin      IN  DATE,
        p_motivo         IN  VARCHAR2,
        p_id_incapacidad OUT NUMBER
    );

END PKG_HISTORIA;
/

CREATE OR REPLACE PACKAGE BODY SISTEMACITASMEDICAS.PKG_HISTORIA AS

    PROCEDURE prc_registrar_consulta(
        p_id_cita     IN NUMBER,
        p_diagnostico IN VARCHAR2,
        p_notas       IN VARCHAR2
    ) IS
        v_id_historia NUMBER;
    BEGIN
        SELECT SISTEMACITASMEDICAS.SEQ_TBL_HISTORIAS_CLINICAS.NEXTVAL INTO v_id_historia FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_historias_clinicas (
            id_historia, id_cita, diagnostico, notas_medicas, fecha_atencion
        ) VALUES (
            v_id_historia, p_id_cita, p_diagnostico, p_notas, SYSTIMESTAMP
        );

        UPDATE SISTEMACITASMEDICAS.tbl_citas
        SET id_estado = 503
        WHERE id_cita = p_id_cita;

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_registrar_consulta;

    PROCEDURE prc_actualizar_historia(
        p_id_historia IN NUMBER,
        p_id_medico   IN NUMBER DEFAULT NULL,
        p_diagnostico IN VARCHAR2,
        p_notas       IN VARCHAR2
    ) IS
        v_medico_cita NUMBER;
    BEGIN
        BEGIN
            SELECT c.id_medico INTO v_medico_cita
            FROM SISTEMACITASMEDICAS.tbl_historias_clinicas h
            JOIN SISTEMACITASMEDICAS.tbl_citas c ON h.id_cita = c.id_cita
            WHERE h.id_historia = p_id_historia;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20036, 'ERROR: No existe la historia clínica #' || p_id_historia || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_cita <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el médico titular puede modificar esta historia clínica.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.tbl_historias_clinicas
        SET diagnostico   = p_diagnostico,
            notas_medicas = p_notas
        WHERE id_historia = p_id_historia;

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_actualizar_historia;

    PROCEDURE prc_emitir_incapacidad(
        p_id_historia    IN  NUMBER,
        p_id_medico      IN  NUMBER DEFAULT NULL,
        p_fecha_inicio   IN  DATE,
        p_fecha_fin      IN  DATE,
        p_motivo         IN  VARCHAR2,
        p_id_incapacidad OUT NUMBER
    ) IS
        v_medico_cita NUMBER;
    BEGIN
        IF p_fecha_inicio IS NULL OR p_fecha_fin IS NULL OR TRUNC(p_fecha_fin) < TRUNC(p_fecha_inicio) THEN
            RAISE_APPLICATION_ERROR(-20040, 'ERROR: La fecha de fin de incapacidad debe ser igual o posterior a la de inicio.');
        END IF;

        IF p_motivo IS NULL OR TRIM(p_motivo) IS NULL THEN
            RAISE_APPLICATION_ERROR(-20040, 'ERROR: Debe indicar el motivo de la incapacidad.');
        END IF;

        BEGIN
            SELECT c.id_medico INTO v_medico_cita
            FROM SISTEMACITASMEDICAS.tbl_historias_clinicas h
            JOIN SISTEMACITASMEDICAS.tbl_citas c ON h.id_cita = c.id_cita
            WHERE h.id_historia = p_id_historia;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(-20036, 'ERROR: No existe la historia clínica #' || p_id_historia || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_cita <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el médico titular puede emitir incapacidades para esta historia.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_INCAPACIDADES.NEXTVAL INTO p_id_incapacidad FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_incapacidades (
            id_incapacidad, id_historia, fecha_inicio, fecha_fin, motivo
        ) VALUES (
            p_id_incapacidad, p_id_historia, TRUNC(p_fecha_inicio), TRUNC(p_fecha_fin), TRIM(p_motivo)
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_emitir_incapacidad;

END PKG_HISTORIA;
/

-- ----------------------------------------------------------------------------
-- 5. Paquete PKG_CITAS: Gestión de agendas, confirmar cita y no asistió
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_CITAS AS

    PROCEDURE prc_reservar_cita(
        p_id_paciente       IN NUMBER,
        p_id_medico         IN NUMBER,
        p_fecha_hora_inicio IN TIMESTAMP,
        p_fecha_hora_fin    IN TIMESTAMP DEFAULT NULL
    );

    PROCEDURE prc_cancelar_cita(
        p_id_cita IN NUMBER
    );

    PROCEDURE prc_confirmar_cita(
        p_id_cita IN NUMBER
    );

    PROCEDURE prc_marcar_no_asistio(
        p_id_cita IN NUMBER
    );

    PROCEDURE prc_cancelacion_masiva(
        p_id_medico IN NUMBER,
        p_fecha     IN DATE
    );

    PROCEDURE prc_crear_bloque_agenda(
        p_id_medico         IN  NUMBER,
        p_fecha_hora_inicio IN  TIMESTAMP,
        p_fecha_hora_fin    IN  TIMESTAMP,
        p_id_agenda         OUT NUMBER
    );

    PROCEDURE prc_cancelar_bloque_agenda(
        p_id_agenda IN NUMBER,
        p_id_medico IN NUMBER DEFAULT NULL
    );

    PROCEDURE prc_calcular_cupos_bloque(
        p_id_agenda         IN  NUMBER,
        p_duracion_min      IN  NUMBER DEFAULT 90,
        p_total_cupos       OUT NUMBER,
        p_cupos_disponibles OUT NUMBER
    );

    PROCEDURE prc_obtener_horarios_disponibles(
        p_id_medico    IN  NUMBER,
        p_fecha        IN  DATE,
        p_duracion_min IN  NUMBER DEFAULT 90,
        p_cursor       OUT SYS_REFCURSOR
    );

END PKG_CITAS;
/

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
          AND TRUNC(fecha_hora_inicio) = TRUNC(p_fecha)
          AND id_estado IN (501, 502);

        SELECT id_agenda
        BULK COLLECT INTO v_agendas
        FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
        WHERE id_medico = p_id_medico
          AND TRUNC(fecha_hora_inicio) = TRUNC(p_fecha)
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
                  AND TRUNC(fecha_hora_inicio) = TRUNC(p_fecha)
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
                f.slot_inicio AS fecha_hora_inicio,
                f.slot_fin    AS fecha_hora_fin,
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
