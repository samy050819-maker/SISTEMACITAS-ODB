
  CREATE OR REPLACE NONEDITIONABLE FUNCTION "SISTEMACITASMEDICAS"."FN_FILTRO_HISTORIAS_MEDICO" (
    p_schema IN VARCHAR2,
    p_table  IN VARCHAR2
) RETURN VARCHAR2
AS
    v_client_id    VARCHAR2(128);
    v_session_user VARCHAR2(128);
    v_id_entidad   NUMBER;
BEGIN
    v_client_id    := UPPER(SYS_CONTEXT('USERENV', 'CLIENT_IDENTIFIER'));
    v_session_user := UPPER(SYS_CONTEXT('USERENV', 'SESSION_USER'));

    IF v_client_id IS NOT NULL THEN
        BEGIN
            SELECT u.ID_ENTIDAD
            INTO   v_id_entidad
            FROM   SISTEMACITASMEDICAS.TBL_USUARIOS u
            WHERE  UPPER(u.USUARIO) = v_client_id;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                v_id_entidad := NULL;
        END;

        -- Administrador (104): acceso sin restricciÃ³n
        IF v_id_entidad = 104 THEN
            RETURN NULL;
        END IF;

        -- MÃ©dico (102): solo historias clÃ­nicas asociadas a sus citas
        IF v_id_entidad = 102 THEN
            RETURN 'ID_CITA IN ('
                || 'SELECT c.ID_CITA FROM SISTEMACITASMEDICAS.TBL_CITAS c '
                || 'JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON c.ID_MEDICO = m.ID_MEDICO '
                || 'JOIN SISTEMACITASMEDICAS.TBL_USUARIOS u ON m.ID_USUARIO = u.ID_USUARIO '
                || 'WHERE UPPER(u.USUARIO) = UPPER(SYS_CONTEXT(''USERENV'', ''CLIENT_IDENTIFIER''))'
                || ')';
        END IF;

        -- Paciente (101): solo sus propias historias clÃ­nicas
        IF v_id_entidad = 101 THEN
            RETURN 'ID_CITA IN ('
                || 'SELECT c.ID_CITA FROM SISTEMACITASMEDICAS.TBL_CITAS c '
                || 'JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE '
                || 'JOIN SISTEMACITASMEDICAS.TBL_USUARIOS u ON p.ID_USUARIO = u.ID_USUARIO '
                || 'WHERE UPPER(u.USUARIO) = UPPER(SYS_CONTEXT(''USERENV'', ''CLIENT_IDENTIFIER''))'
                || ')';
        END IF;

        -- FarmacÃ©utico (103), Recepcionista (105) o usuario desconocido: sin acceso
        RETURN '1=0';
    END IF;

    -- Fallback para consultas directas como owner del esquema en SQL*Plus/SQL Developer
    IF v_session_user = 'SISTEMACITASMEDICAS' THEN
        RETURN NULL;
    END IF;

    RETURN '1=0';
END FN_FILTRO_HISTORIAS_MEDICO;
/


  CREATE OR REPLACE NONEDITIONABLE PACKAGE "SISTEMACITASMEDICAS"."PKG_CITAS" AS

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
        p_duracion_min      IN  NUMBER DEFAULT 60,
        p_total_cupos       OUT NUMBER,
        p_cupos_disponibles OUT NUMBER
    );

    PROCEDURE prc_obtener_horarios_disponibles(
        p_id_medico    IN  NUMBER,
        p_fecha        IN  DATE,
        p_duracion_min IN  NUMBER DEFAULT 60,
        p_cursor       OUT SYS_REFCURSOR
    );

END PKG_CITAS;
/
CREATE OR REPLACE NONEDITIONABLE PACKAGE BODY "SISTEMACITASMEDICAS"."PKG_CITAS" AS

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
        v_fin := NVL(p_fecha_hora_fin, p_fecha_hora_inicio + INTERVAL '1' HOUR);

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
                RAISE_APPLICATION_ERROR(-20003, 'ERROR: El mÃ©dico especificado no existe.');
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
            RAISE_APPLICATION_ERROR(-20001, 'ERROR: El mÃ©dico ya tiene una cita programada en esa franja horaria.');
        WHEN EXC_FUERA_DE_AGENDA THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20002, 'ERROR: El horario solicitado estÃ¡ fuera de los bloques disponibles del mÃ©dico.');
        WHEN EXC_LOCK_TIMEOUT THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(-20001, 'ERROR: Otra sesiÃ³n estÃ¡ agendando con este mÃ©dico en este momento. Intente nuevamente.');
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
                    'Cita ' || v_citas(i) || ' cancelada masivamente por ausencia del mÃ©dico ' || p_id_medico,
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
            RAISE_APPLICATION_ERROR(-20003, 'ERROR: El mÃ©dico especificado no existe.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.tbl_agendas_medicos
        WHERE id_medico = p_id_medico
          AND id_estado IN (401, 402)
          AND p_fecha_hora_inicio < fecha_hora_fin
          AND p_fecha_hora_fin    > fecha_hora_inicio;

        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20041, 'ERROR: El bloque se solapa con otro bloque de agenda activo del mÃ©dico.');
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
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: No tiene permisos para cancelar bloques de otro mÃ©dico.');
        END IF;

        IF v_estado_bloque NOT IN (401, 402) THEN
            RAISE_APPLICATION_ERROR(-20042, 'ERROR: El bloque de agenda ya no estÃ¡ activo.');
        END IF;

        SELECT COUNT(*) INTO v_citas_activas
        FROM SISTEMACITASMEDICAS.tbl_citas
        WHERE id_agenda = p_id_agenda
          AND id_estado IN (501, 502);

        IF v_citas_activas > 0 THEN
            RAISE_APPLICATION_ERROR(-20042, 'ERROR: El bloque tiene ' || v_citas_activas || ' cita(s) activa(s). Cancele las citas primero o use cancelaciÃ³n masiva.');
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
        p_duracion_min      IN  NUMBER DEFAULT 60,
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
            RAISE_APPLICATION_ERROR(-20008, 'ERROR: La duraciÃ³n de la cita debe ser mayor a 0 minutos.');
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
        p_duracion_min IN  NUMBER DEFAULT 60,
        p_cursor       OUT SYS_REFCURSOR
    ) IS
    BEGIN
        IF p_duracion_min <= 0 THEN
            RAISE_APPLICATION_ERROR(-20008, 'ERROR: La duraciÃ³n de la cita debe ser mayor a 0 minutos.');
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


  CREATE OR REPLACE NONEDITIONABLE PACKAGE "SISTEMACITASMEDICAS"."PKG_FARMACIA" AS

    -- HU05: Dispensar medicamento sobre detalle pendiente existente
    PROCEDURE prc_dispensar_medicamento(
        p_id_receta       IN NUMBER,
        p_id_medicamento  IN NUMBER,
        p_cantidad        IN NUMBER,
        p_id_farmaceutico IN NUMBER DEFAULT NULL
    );

    -- HU05: Crear cabecera de receta mÃ©dica asociada a una historia clÃ­nica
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
CREATE OR REPLACE NONEDITIONABLE PACKAGE BODY "SISTEMACITASMEDICAS"."PKG_FARMACIA" AS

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

        -- 2. Bloquear y validar el detalle especÃ­fico de ese medicamento en la receta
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
            RAISE_APPLICATION_ERROR(-20033, 'ERROR: El Ã­tem de receta se encuentra anulado.');
        END IF;

        IF v_cantidad_pendiente <= 0 OR v_estado_detalle = 703 THEN
            RAISE_APPLICATION_ERROR(-20035, 'ERROR: Este medicamento ya fue dispensado completamente en la receta.');
        END IF;

        IF p_cantidad > v_cantidad_pendiente THEN
            RAISE_APPLICATION_ERROR(-20035, 'ERROR: La cantidad solicitada (' || p_cantidad || ') supera la cantidad pendiente (' || v_cantidad_pendiente || ').');
        END IF;

        -- 3. Bloqueo pesimista del inventario y validaciÃ³n de stock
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

        -- 4. Descontar inventario (dispara TRG_ALERTA_STOCK si cae bajo mÃ­nimo)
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
                RAISE_APPLICATION_ERROR(-20036, 'ERROR: No existe la historia clÃ­nica #' || p_id_historia || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_cita <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el mÃ©dico titular de la consulta puede emitir recetas para esta historia.');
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


  CREATE OR REPLACE NONEDITIONABLE PACKAGE "SISTEMACITASMEDICAS"."PKG_HISTORIA" AS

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
CREATE OR REPLACE NONEDITIONABLE PACKAGE BODY "SISTEMACITASMEDICAS"."PKG_HISTORIA" AS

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
                RAISE_APPLICATION_ERROR(-20036, 'ERROR: No existe la historia clÃ­nica #' || p_id_historia || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_cita <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el mÃ©dico titular puede modificar esta historia clÃ­nica.');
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
                RAISE_APPLICATION_ERROR(-20036, 'ERROR: No existe la historia clÃ­nica #' || p_id_historia || '.');
        END;

        IF p_id_medico IS NOT NULL AND v_medico_cita <> p_id_medico THEN
            RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el mÃ©dico titular puede emitir incapacidades para esta historia.');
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


  CREATE OR REPLACE NONEDITIONABLE PACKAGE "SISTEMACITASMEDICAS"."PKG_REPORTES" AS

    -- HU10: Reporte gerencial en consola usando cursores explícitos por rango de fechas
    PROCEDURE prc_resumen_actividad(
        p_fecha_inicio IN DATE,
        p_fecha_fin    IN DATE
    );

    -- Variante con SYS_REFCURSOR lista para el dashboard del frontend
    PROCEDURE prc_reporte_medicos_cursor(
        p_fecha_inicio IN  DATE,
        p_fecha_fin    IN  DATE,
        p_cursor       OUT SYS_REFCURSOR
    );

END pkg_reportes;
/
CREATE OR REPLACE NONEDITIONABLE PACKAGE BODY "SISTEMACITASMEDICAS"."PKG_REPORTES" AS

    ----------------------------------------------------------------------------
    -- HU10: Resumen de Actividad por Rango de Fechas (Cursores Explícitos)
    ----------------------------------------------------------------------------
    PROCEDURE prc_resumen_actividad(
        p_fecha_inicio IN DATE,
        p_fecha_fin    IN DATE
    ) IS
        v_ts_inicio TIMESTAMP(6);
        v_ts_fin    TIMESTAMP(6);

        -- Cursor explícito 1: Totales agrupados por estado (usando TBL_PARAMETROS normalizada)
        CURSOR c_por_estado (cp_ini TIMESTAMP, cp_fin TIMESTAMP) IS
            SELECT
                p.id_parametro AS id_estado,
                p.valor        AS nombre_estado,
                COUNT(c.id_cita) AS cantidad
            FROM SISTEMACITASMEDICAS.tbl_parametros p
            LEFT JOIN SISTEMACITASMEDICAS.tbl_citas c
                ON c.id_estado = p.id_parametro
               AND c.fecha_hora_inicio >= cp_ini
               AND c.fecha_hora_inicio <  cp_fin
            WHERE p.nombre = 'ESTADO_CITA'
            GROUP BY p.id_parametro, p.valor
            ORDER BY p.id_parametro;

        -- Cursor explícito 2: Productividad y cancelaciones por médico (modelo 1:N directo)
        CURSOR c_por_medico (cp_ini TIMESTAMP, cp_fin TIMESTAMP) IS
            SELECT
                m.id_medico,
                m.nombres || ' ' || m.apellidos AS nombre_medico,
                COUNT(c.id_cita) AS total_citas,
                SUM(CASE WHEN c.id_estado = 503 THEN 1 ELSE 0 END) AS atendidas,
                SUM(CASE WHEN c.id_estado = 504 THEN 1 ELSE 0 END) AS canceladas,
                SUM(CASE WHEN c.id_estado IN (501, 502) THEN 1 ELSE 0 END) AS pendientes,
                SUM(CASE WHEN c.id_estado = 505 THEN 1 ELSE 0 END) AS no_asistio
            FROM SISTEMACITASMEDICAS.tbl_medicos m
            JOIN SISTEMACITASMEDICAS.tbl_citas c
                ON c.id_medico = m.id_medico
            WHERE c.fecha_hora_inicio >= cp_ini
              AND c.fecha_hora_inicio <  cp_fin
            GROUP BY m.id_medico, m.nombres, m.apellidos
            ORDER BY total_citas DESC, nombre_medico;

        r_estado           c_por_estado%ROWTYPE;
        r_medico           c_por_medico%ROWTYPE;

        v_total_global     NUMBER := 0;
        v_total_canceladas NUMBER := 0;
        v_pct_cancelacion  NUMBER := 0;
        v_pct_medico       NUMBER := 0;
        v_hay_medicos      BOOLEAN := FALSE;
    BEGIN
        IF p_fecha_inicio IS NULL OR p_fecha_fin IS NULL THEN
            RAISE_APPLICATION_ERROR(-20010, 'ERROR: Debe indicar fecha de inicio y fecha de fin.');
        END IF;

        IF TRUNC(p_fecha_fin) < TRUNC(p_fecha_inicio) THEN
            RAISE_APPLICATION_ERROR(-20011, 'ERROR: La fecha de fin no puede ser anterior a la fecha de inicio.');
        END IF;

        -- Rango exacto [00:00:00 del día inicio, 00:00:00 del día siguiente al fin)
        v_ts_inicio := CAST(TRUNC(p_fecha_inicio) AS TIMESTAMP);
        v_ts_fin    := CAST(TRUNC(p_fecha_fin) + 1 AS TIMESTAMP);

        DBMS_OUTPUT.PUT_LINE('========================================================================');
        DBMS_OUTPUT.PUT_LINE('  REPORTE GERENCIAL DE CITAS MEDICAS ('
            || TO_CHAR(p_fecha_inicio, 'DD/MM/YYYY') || ' al '
            || TO_CHAR(p_fecha_fin, 'DD/MM/YYYY') || ')');
        DBMS_OUTPUT.PUT_LINE('========================================================================');

        -- 1. Recorrido del Cursor Explícito por Estado
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '1. RESUMEN POR ESTADO DE CITA:');
        DBMS_OUTPUT.PUT_LINE(RPAD('ESTADO', 22) || LPAD('CANTIDAD', 12));
        DBMS_OUTPUT.PUT_LINE(RPAD('-', 34, '-'));

        OPEN c_por_estado(v_ts_inicio, v_ts_fin);
        LOOP
            FETCH c_por_estado INTO r_estado;
            EXIT WHEN c_por_estado%NOTFOUND;

            DBMS_OUTPUT.PUT_LINE(
                RPAD(r_estado.nombre_estado, 22) ||
                LPAD(TO_CHAR(r_estado.cantidad), 12)
            );

            v_total_global := v_total_global + r_estado.cantidad;
            IF r_estado.id_estado = 504 THEN
                v_total_canceladas := r_estado.cantidad;
            END IF;
        END LOOP;
        CLOSE c_por_estado;

        IF v_total_global > 0 THEN
            v_pct_cancelacion := ROUND((v_total_canceladas * 100) / v_total_global, 2);
        END IF;

        DBMS_OUTPUT.PUT_LINE(RPAD('-', 34, '-'));
        DBMS_OUTPUT.PUT_LINE(RPAD('TOTAL GENERAL', 22) || LPAD(TO_CHAR(v_total_global), 12));
        DBMS_OUTPUT.PUT_LINE('Tasa global de cancelacion: ' || v_pct_cancelacion || '%');

        -- 2. Recorrido del Cursor Explícito por Médico
        DBMS_OUTPUT.PUT_LINE(CHR(10) || '2. PRODUCTIVIDAD POR MEDICO:');
        DBMS_OUTPUT.PUT_LINE(
            RPAD('MEDICO', 30) ||
            LPAD('TOTAL', 7)   ||
            LPAD('ATEN', 7)    ||
            LPAD('CANC', 7)    ||
            LPAD('PEND', 7)    ||
            LPAD('NAS', 6)     ||
            LPAD('%CANC', 8)
        );
        DBMS_OUTPUT.PUT_LINE(RPAD('-', 72, '-'));

        OPEN c_por_medico(v_ts_inicio, v_ts_fin);
        LOOP
            FETCH c_por_medico INTO r_medico;
            EXIT WHEN c_por_medico%NOTFOUND;

            v_hay_medicos := TRUE;
            v_pct_medico  := ROUND((r_medico.canceladas * 100) / NULLIF(r_medico.total_citas, 0), 1);

            DBMS_OUTPUT.PUT_LINE(
                RPAD(SUBSTR(r_medico.nombre_medico, 1, 29), 30) ||
                LPAD(TO_CHAR(r_medico.total_citas), 7)          ||
                LPAD(TO_CHAR(r_medico.atendidas), 7)            ||
                LPAD(TO_CHAR(r_medico.canceladas), 7)           ||
                LPAD(TO_CHAR(r_medico.pendientes), 7)           ||
                LPAD(TO_CHAR(r_medico.no_asistio), 6)           ||
                LPAD(TO_CHAR(v_pct_medico) || '%', 8)
            );
        END LOOP;
        CLOSE c_por_medico;

        IF NOT v_hay_medicos THEN
            DBMS_OUTPUT.PUT_LINE('No se registraron citas en el rango de fechas consultado.');
        END IF;

        DBMS_OUTPUT.PUT_LINE('========================================================================');

    EXCEPTION
        WHEN OTHERS THEN
            IF c_por_estado%ISOPEN THEN CLOSE c_por_estado; END IF;
            IF c_por_medico%ISOPEN THEN CLOSE c_por_medico; END IF;
            RAISE;
    END prc_resumen_actividad;

    ----------------------------------------------------------------------------
    -- Reporte por Médico en SYS_REFCURSOR (para consumo desde el Frontend)
    ----------------------------------------------------------------------------
    PROCEDURE prc_reporte_medicos_cursor(
        p_fecha_inicio IN  DATE,
        p_fecha_fin    IN  DATE,
        p_cursor       OUT SYS_REFCURSOR
    ) IS
        v_ts_inicio TIMESTAMP(6);
        v_ts_fin    TIMESTAMP(6);
    BEGIN
        IF p_fecha_inicio IS NULL OR p_fecha_fin IS NULL THEN
            RAISE_APPLICATION_ERROR(-20010, 'ERROR: Debe indicar fecha de inicio y fecha de fin.');
        END IF;

        IF TRUNC(p_fecha_fin) < TRUNC(p_fecha_inicio) THEN
            RAISE_APPLICATION_ERROR(-20011, 'ERROR: La fecha de fin no puede ser anterior a la fecha de inicio.');
        END IF;

        v_ts_inicio := CAST(TRUNC(p_fecha_inicio) AS TIMESTAMP);
        v_ts_fin    := CAST(TRUNC(p_fecha_fin) + 1 AS TIMESTAMP);

        OPEN p_cursor FOR
            SELECT
                m.id_medico,
                m.nombres || ' ' || m.apellidos AS nombre_medico,
                COUNT(c.id_cita) AS total_citas,
                SUM(CASE WHEN c.id_estado = 501 THEN 1 ELSE 0 END) AS programadas,
                SUM(CASE WHEN c.id_estado = 502 THEN 1 ELSE 0 END) AS confirmadas,
                SUM(CASE WHEN c.id_estado = 503 THEN 1 ELSE 0 END) AS atendidas,
                SUM(CASE WHEN c.id_estado = 504 THEN 1 ELSE 0 END) AS canceladas,
                SUM(CASE WHEN c.id_estado = 505 THEN 1 ELSE 0 END) AS no_asistio,
                ROUND(
                    SUM(CASE WHEN c.id_estado = 504 THEN 1 ELSE 0 END) * 100
                    / NULLIF(COUNT(c.id_cita), 0),
                    2
                ) AS porcentaje_cancelacion
            FROM SISTEMACITASMEDICAS.tbl_medicos m
            JOIN SISTEMACITASMEDICAS.tbl_citas c
                ON c.id_medico = m.id_medico
            WHERE c.fecha_hora_inicio >= v_ts_inicio
              AND c.fecha_hora_inicio <  v_ts_fin
            GROUP BY m.id_medico, m.nombres, m.apellidos
            ORDER BY total_citas DESC, nombre_medico;
    END prc_reporte_medicos_cursor;

END pkg_reportes;
/


  CREATE OR REPLACE NONEDITIONABLE PACKAGE "SISTEMACITASMEDICAS"."PKG_USUARIOS" AS

    PROCEDURE prc_registrar_paciente(
        p_id_tipo_documento IN  NUMBER,
        p_numero_documento  IN  VARCHAR2,
        p_usuario           IN  VARCHAR2,
        p_contrasena        IN  VARCHAR2,
        p_nombres           IN  VARCHAR2,
        p_apellidos         IN  VARCHAR2,
        p_fecha_nacimiento  IN  DATE     DEFAULT NULL,
        p_grupo_sanguineo   IN  VARCHAR2 DEFAULT NULL,
        p_id_genero         IN  NUMBER   DEFAULT NULL,
        p_correo            IN  VARCHAR2 DEFAULT NULL,
        p_telefono          IN  VARCHAR2 DEFAULT NULL,
        p_id_usuario        OUT NUMBER,
        p_id_paciente       OUT NUMBER
    );

    PROCEDURE prc_registrar_staff(
        p_id_entidad          IN  NUMBER,
        p_id_tipo_documento   IN  NUMBER,
        p_numero_documento    IN  VARCHAR2,
        p_usuario             IN  VARCHAR2,
        p_contrasena          IN  VARCHAR2,
        p_nombres             IN  VARCHAR2,
        p_apellidos           IN  VARCHAR2,
        p_telefono            IN  VARCHAR2 DEFAULT NULL,
        p_correo              IN  VARCHAR2 DEFAULT NULL,
        p_tarjeta_profesional IN  VARCHAR2 DEFAULT NULL,
        p_id_especialidad     IN  NUMBER   DEFAULT NULL,
        p_id_usuario          OUT NUMBER,
        p_id_perfil           OUT NUMBER
    );

    PROCEDURE prc_cambiar_estado_usuario(
        p_id_usuario IN NUMBER,
        p_id_estado  IN NUMBER
    );

END PKG_USUARIOS;
/
CREATE OR REPLACE NONEDITIONABLE PACKAGE BODY "SISTEMACITASMEDICAS"."PKG_USUARIOS" AS

    PROCEDURE prc_registrar_paciente(
        p_id_tipo_documento IN  NUMBER,
        p_numero_documento  IN  VARCHAR2,
        p_usuario           IN  VARCHAR2,
        p_contrasena        IN  VARCHAR2,
        p_nombres           IN  VARCHAR2,
        p_apellidos         IN  VARCHAR2,
        p_fecha_nacimiento  IN  DATE     DEFAULT NULL,
        p_grupo_sanguineo   IN  VARCHAR2 DEFAULT NULL,
        p_id_genero         IN  NUMBER   DEFAULT NULL,
        p_correo            IN  VARCHAR2 DEFAULT NULL,
        p_telefono          IN  VARCHAR2 DEFAULT NULL,
        p_id_usuario        OUT NUMBER,
        p_id_paciente       OUT NUMBER
    ) IS
        v_cnt       NUMBER;
        v_doc       VARCHAR2(30)  := TRIM(p_numero_documento);
        v_user      VARCHAR2(50)  := TRIM(p_usuario);
        v_correo    VARCHAR2(100) := LOWER(TRIM(p_correo));
        v_log_id    NUMBER;
    BEGIN
        IF p_id_tipo_documento IS NULL OR v_doc IS NULL OR v_user IS NULL
           OR p_contrasena IS NULL OR TRIM(p_nombres) IS NULL OR TRIM(p_apellidos) IS NULL THEN
            RAISE_APPLICATION_ERROR(-20019, 'ERROR: Tipo de documento, nÃºmero de documento, usuario, contraseÃ±a, nombres y apellidos son obligatorios.');
        END IF;

        -- Validar tipo de documento (901-906)
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
        WHERE ID_PARAMETRO = p_id_tipo_documento AND NOMBRE = 'TIPO_DOCUMENTO';
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20020, 'ERROR: El tipo de documento especificado no es vÃ¡lido.');
        END IF;

        -- Validar gÃ©nero (301-303) si viene informado
        IF p_id_genero IS NOT NULL THEN
            SELECT COUNT(*) INTO v_cnt
            FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
            WHERE ID_PARAMETRO = p_id_genero AND NOMBRE = 'GENERO';
            IF v_cnt = 0 THEN
                RAISE_APPLICATION_ERROR(-20021, 'ERROR: El gÃ©nero especificado no es vÃ¡lido.');
            END IF;
        END IF;

        -- Validar unicidad de USUARIO
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_USUARIOS
        WHERE UPPER(USUARIO) = UPPER(v_user);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20022, 'ERROR: El nombre de usuario ya estÃ¡ registrado.');
        END IF;

        -- Validar unicidad de (ID_TIPO_DOCUMENTO, NUMERO_DOCUMENTO)
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_USUARIOS
        WHERE ID_TIPO_DOCUMENTO = p_id_tipo_documento
          AND UPPER(NUMERO_DOCUMENTO) = UPPER(v_doc);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20023, 'ERROR: Ya existe un usuario registrado con ese tipo y nÃºmero de documento.');
        END IF;

        -- Validar unicidad de correo en TBL_PACIENTES si viene informado
        IF v_correo IS NOT NULL THEN
            SELECT COUNT(*) INTO v_cnt
            FROM SISTEMACITASMEDICAS.TBL_PACIENTES
            WHERE LOWER(CORREO) = v_correo;
            IF v_cnt > 0 THEN
                RAISE_APPLICATION_ERROR(-20024, 'ERROR: El correo electrÃ³nico ya se encuentra registrado.');
            END IF;
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_USUARIOS.NEXTVAL INTO p_id_usuario FROM DUAL;
        SELECT SISTEMACITASMEDICAS.SEQ_TBL_PACIENTES.NEXTVAL INTO p_id_paciente FROM DUAL;
        SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.TBL_USUARIOS (
            ID_USUARIO, ID_ENTIDAD, ID_ESTADO, USUARIO, CONTRASENA, FECHA_CREACION,
            ID_TIPO_DOCUMENTO, NUMERO_DOCUMENTO
        ) VALUES (
            p_id_usuario, 101, 201, v_user, p_contrasena, SYSDATE,
            p_id_tipo_documento, v_doc
        );

        INSERT INTO SISTEMACITASMEDICAS.TBL_PACIENTES (
            ID_PACIENTE, ID_USUARIO, NOMBRES, APELLIDOS, FECHA_NACIMIENTO,
            GRUPO_SANGUINEO, ID_GENERO, CORREO, TELEFONO
        ) VALUES (
            p_id_paciente, p_id_usuario, TRIM(p_nombres), TRIM(p_apellidos), p_fecha_nacimiento,
            UPPER(TRIM(p_grupo_sanguineo)), p_id_genero, v_correo, TRIM(p_telefono)
        );

        INSERT INTO SISTEMACITASMEDICAS.LOG_AUDITORIA (
            ID_LOG, USUARIO_ORACLE, ACCION, TABLA_AFECTADA, DETALLES, FECHA_HORA
        ) VALUES (
            v_log_id, USER, 'REGISTRO PACIENTE', 'TBL_PACIENTES',
            'Registro web paciente id_usuario=' || p_id_usuario || ', id_paciente=' || p_id_paciente || ', doc=' || v_doc,
            SYSTIMESTAMP
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_registrar_paciente;

    PROCEDURE prc_registrar_staff(
        p_id_entidad          IN  NUMBER,
        p_id_tipo_documento   IN  NUMBER,
        p_numero_documento    IN  VARCHAR2,
        p_usuario             IN  VARCHAR2,
        p_contrasena          IN  VARCHAR2,
        p_nombres             IN  VARCHAR2,
        p_apellidos           IN  VARCHAR2,
        p_telefono            IN  VARCHAR2 DEFAULT NULL,
        p_correo              IN  VARCHAR2 DEFAULT NULL,
        p_tarjeta_profesional IN  VARCHAR2 DEFAULT NULL,
        p_id_especialidad     IN  NUMBER   DEFAULT NULL,
        p_id_usuario          OUT NUMBER,
        p_id_perfil           OUT NUMBER
    ) IS
        v_cnt    NUMBER;
        v_doc    VARCHAR2(30)  := TRIM(p_numero_documento);
        v_user   VARCHAR2(50)  := TRIM(p_usuario);
        v_correo VARCHAR2(100) := LOWER(TRIM(p_correo));
        v_tp     VARCHAR2(50)  := TRIM(p_tarjeta_profesional);
        v_log_id NUMBER;
    BEGIN
        IF p_id_entidad NOT IN (102, 103, 104, 105) THEN
            RAISE_APPLICATION_ERROR(-20025, 'ERROR: Tipo de entidad invÃ¡lido para personal (permitidos: 102, 103, 104, 105).');
        END IF;

        IF p_id_tipo_documento IS NULL OR v_doc IS NULL OR v_user IS NULL OR p_contrasena IS NULL THEN
            RAISE_APPLICATION_ERROR(-20019, 'ERROR: Tipo de documento, nÃºmero de documento, usuario y contraseÃ±a son obligatorios.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
        WHERE ID_PARAMETRO = p_id_tipo_documento AND NOMBRE = 'TIPO_DOCUMENTO';
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20020, 'ERROR: El tipo de documento especificado no es vÃ¡lido.');
        END IF;

        SELECT COUNT(*) INTO v_cnt FROM SISTEMACITASMEDICAS.TBL_USUARIOS WHERE UPPER(USUARIO) = UPPER(v_user);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20022, 'ERROR: El nombre de usuario ya estÃ¡ registrado.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_USUARIOS
        WHERE ID_TIPO_DOCUMENTO = p_id_tipo_documento AND UPPER(NUMERO_DOCUMENTO) = UPPER(v_doc);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20023, 'ERROR: Ya existe un usuario registrado con ese tipo y nÃºmero de documento.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_USUARIOS.NEXTVAL INTO p_id_usuario FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.TBL_USUARIOS (
            ID_USUARIO, ID_ENTIDAD, ID_ESTADO, USUARIO, CONTRASENA, FECHA_CREACION,
            ID_TIPO_DOCUMENTO, NUMERO_DOCUMENTO
        ) VALUES (
            p_id_usuario, p_id_entidad, 201, v_user, p_contrasena, SYSDATE,
            p_id_tipo_documento, v_doc
        );

        IF p_id_entidad = 102 THEN
            IF v_tp IS NULL OR p_id_especialidad IS NULL OR TRIM(p_nombres) IS NULL OR TRIM(p_apellidos) IS NULL THEN
                RAISE_APPLICATION_ERROR(-20026, 'ERROR: Para mÃ©dicos se requiere especialidad, tarjeta profesional, nombres y apellidos.');
            END IF;
            SELECT SISTEMACITASMEDICAS.SEQ_TBL_MEDICOS.NEXTVAL INTO p_id_perfil FROM DUAL;
            INSERT INTO SISTEMACITASMEDICAS.TBL_MEDICOS (
                ID_MEDICO, ID_USUARIO, ID_ESPECIALIDAD, TARJETA_PROFESIONAL, NOMBRES, APELLIDOS, TELEFONO, CORREO
            ) VALUES (
                p_id_perfil, p_id_usuario, p_id_especialidad, v_tp, TRIM(p_nombres), TRIM(p_apellidos), TRIM(p_telefono), v_correo
            );
        ELSIF p_id_entidad = 103 THEN
            IF v_tp IS NULL OR TRIM(p_nombres) IS NULL OR TRIM(p_apellidos) IS NULL THEN
                RAISE_APPLICATION_ERROR(-20027, 'ERROR: Para farmacÃ©uticos se requiere tarjeta profesional, nombres y apellidos.');
            END IF;
            SELECT SISTEMACITASMEDICAS.SEQ_TBL_FARMACEUTICOS.NEXTVAL INTO p_id_perfil FROM DUAL;
            INSERT INTO SISTEMACITASMEDICAS.TBL_FARMACEUTICOS (
                ID_FARMACEUTICO, ID_USUARIO, TARJETA_PROFESIONAL, NOMBRES, APELLIDOS, TELEFONO, CORREO
            ) VALUES (
                p_id_perfil, p_id_usuario, v_tp, TRIM(p_nombres), TRIM(p_apellidos), TRIM(p_telefono), v_correo
            );
        ELSIF p_id_entidad = 105 THEN
            IF TRIM(p_nombres) IS NULL OR TRIM(p_apellidos) IS NULL THEN
                RAISE_APPLICATION_ERROR(-20028, 'ERROR: Para recepcionistas se requiere nombres y apellidos.');
            END IF;
            SELECT SISTEMACITASMEDICAS.SEQ_TBL_RECEPCIONISTAS.NEXTVAL INTO p_id_perfil FROM DUAL;
            INSERT INTO SISTEMACITASMEDICAS.TBL_RECEPCIONISTAS (
                ID_RECEPCIONISTA, ID_USUARIO, NOMBRES, APELLIDOS, TELEFONO, CORREO
            ) VALUES (
                p_id_perfil, p_id_usuario, TRIM(p_nombres), TRIM(p_apellidos), TRIM(p_telefono), v_correo
            );
        ELSE
            p_id_perfil := p_id_usuario;
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;
        INSERT INTO SISTEMACITASMEDICAS.LOG_AUDITORIA (
            ID_LOG, USUARIO_ORACLE, ACCION, TABLA_AFECTADA, DETALLES, FECHA_HORA
        ) VALUES (
            v_log_id, USER, 'ALTA STAFF', 'TBL_USUARIOS',
            'Alta usuario id_usuario=' || p_id_usuario || ', id_entidad=' || p_id_entidad || ', usuario=' || v_user,
            SYSTIMESTAMP
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_registrar_staff;

    PROCEDURE prc_cambiar_estado_usuario(
        p_id_usuario IN NUMBER,
        p_id_estado  IN NUMBER
    ) IS
        v_cnt    NUMBER;
        v_log_id NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
        WHERE ID_PARAMETRO = p_id_estado AND NOMBRE = 'ESTADO_USUARIO';
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20029, 'ERROR: Estado de usuario invÃ¡lido.');
        END IF;

        UPDATE SISTEMACITASMEDICAS.TBL_USUARIOS
        SET ID_ESTADO = p_id_estado
        WHERE ID_USUARIO = p_id_usuario;

        IF SQL%ROWCOUNT = 0 THEN
            RAISE_APPLICATION_ERROR(-20030, 'ERROR: Usuario no encontrado.');
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_LOG_AUDITORIA.NEXTVAL INTO v_log_id FROM DUAL;
        INSERT INTO SISTEMACITASMEDICAS.LOG_AUDITORIA (
            ID_LOG, USUARIO_ORACLE, ACCION, TABLA_AFECTADA, DETALLES, FECHA_HORA
        ) VALUES (
            v_log_id, USER, 'CAMBIO ESTADO USUARIO', 'TBL_USUARIOS',
            'Usuario id_usuario=' || p_id_usuario || ' cambiado a id_estado=' || p_id_estado,
            SYSTIMESTAMP
        );

        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END prc_cambiar_estado_usuario;

END PKG_USUARIOS;
/


  CREATE OR REPLACE NONEDITIONABLE TRIGGER "SISTEMACITASMEDICAS"."TRG_ALERTA_STOCK"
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
            'URGENTE: Medicamento ' || :NEW.id_medicamento || ' por debajo del stock mÃ­nimo. Quedan ' || :NEW.stock_disponible || ' unidades (MÃ­nimo: ' || :NEW.stock_minimo || ').',
            SYSTIMESTAMP
        );
    END IF;
END;
/
ALTER TRIGGER "SISTEMACITASMEDICAS"."TRG_ALERTA_STOCK" ENABLE;


  CREATE OR REPLACE NONEDITIONABLE TRIGGER "SISTEMACITASMEDICAS"."TRG_AUDIT_HISTORIA"
AFTER UPDATE OR DELETE ON SISTEMACITASMEDICAS.tbl_historias_clinicas
FOR EACH ROW
DECLARE
    v_accion  VARCHAR2(20);
    v_detalle VARCHAR2(4000);
    v_log_id  NUMBER;
BEGIN
    IF UPDATING THEN
        v_accion := 'UPDATE';
        v_detalle := 'Historia #' || :OLD.id_historia || ' modificada. DiagnÃ³stico antes: ' || :OLD.diagnostico || ' | Ahora: ' || :NEW.diagnostico;
    ELSIF DELETING THEN
        v_accion := 'DELETE';
        v_detalle := 'Historia #' || :OLD.id_historia || ' eliminada. DiagnÃ³stico previo: ' || :OLD.diagnostico;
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
ALTER TRIGGER "SISTEMACITASMEDICAS"."TRG_AUDIT_HISTORIA" ENABLE;


  CREATE OR REPLACE NONEDITIONABLE TRIGGER "SISTEMACITASMEDICAS"."TRG_VALIDAR_CITA_HISTORIA"
BEFORE INSERT ON SISTEMACITASMEDICAS.tbl_historias_clinicas
FOR EACH ROW
DECLARE
    v_estado_cita NUMBER;
BEGIN
    SELECT id_estado INTO v_estado_cita
    FROM SISTEMACITASMEDICAS.tbl_citas
    WHERE id_cita = :NEW.id_cita;

    IF v_estado_cita NOT IN (501, 502) THEN
        RAISE_APPLICATION_ERROR(-20012, 'ERROR: La cita no estÃ¡ en estado vÃ¡lido (Programada/Confirmada) para atenciÃ³n.');
    END IF;
END;
/
ALTER TRIGGER "SISTEMACITASMEDICAS"."TRG_VALIDAR_CITA_HISTORIA" ENABLE;

