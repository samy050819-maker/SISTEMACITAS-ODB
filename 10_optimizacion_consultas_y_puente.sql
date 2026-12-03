-- =============================================================================
-- 10_optimizacion_consultas_y_puente.sql
-- Optimiza llamadas repetidas desde el backend y mueve consultas/filtros
-- a paquetes PL/SQL con SYS_REFCURSOR y parámetros OUT.
-- =============================================================================

SET DEFINE OFF;
SET SQLBLANKLINES ON;

-- -----------------------------------------------------------------------------
-- 1. PKG_NOTIFICACIONES: Devuelve alertas + contadores en una sola llamada
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_NOTIFICACIONES AS

    FUNCTION fn_contar_stock_critico RETURN NUMBER;

    PROCEDURE prc_obtener_notificaciones(
        p_id_entidad         IN  NUMBER,
        p_id_perfil          IN  NUMBER,
        p_stock_critico      OUT NUMBER,
        p_recetas_pendientes OUT NUMBER,
        p_cursor             OUT SYS_REFCURSOR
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
        p_id_entidad         IN  NUMBER,
        p_id_perfil          IN  NUMBER,
        p_stock_critico      OUT NUMBER,
        p_recetas_pendientes OUT NUMBER,
        p_cursor             OUT SYS_REFCURSOR
    ) IS
    BEGIN
        IF p_id_entidad IN (103, 104) THEN
            p_stock_critico := fn_contar_stock_critico;

            SELECT COUNT(*)
            INTO p_recetas_pendientes
            FROM SISTEMACITASMEDICAS.TBL_RECETAS_MEDICAS
            WHERE ID_ESTADO IN (601, 602);
        ELSE
            p_stock_critico := 0;
            p_recetas_pendientes := 0;
        END IF;

        IF p_id_entidad = 104 THEN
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

-- -----------------------------------------------------------------------------
-- 2. PKG_HISTORIA: prc_registrar_consulta valida médico y devuelve p_id_historia
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_HISTORIA AS

    PROCEDURE prc_registrar_consulta(
        p_id_cita     IN  NUMBER,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_diagnostico IN  VARCHAR2,
        p_notas       IN  VARCHAR2,
        p_id_historia OUT NUMBER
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
        p_id_cita     IN  NUMBER,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_diagnostico IN  VARCHAR2,
        p_notas       IN  VARCHAR2,
        p_id_historia OUT NUMBER
    ) IS
        v_id_historia NUMBER;
        v_medico_cita NUMBER;
    BEGIN
        IF p_id_medico IS NOT NULL THEN
            BEGIN
                SELECT id_medico INTO v_medico_cita
                FROM SISTEMACITASMEDICAS.tbl_citas
                WHERE id_cita = p_id_cita;
            EXCEPTION
                WHEN NO_DATA_FOUND THEN
                    RAISE_APPLICATION_ERROR(-20035, 'ERROR: No existe la cita #' || p_id_cita || '.');
            END;

            IF v_medico_cita <> p_id_medico THEN
                RAISE_APPLICATION_ERROR(-20037, 'ERROR: Solo el médico titular puede registrar historia clínica sobre esta cita.');
            END IF;
        END IF;

        SELECT SISTEMACITASMEDICAS.SEQ_TBL_HISTORIAS_CLINICAS.NEXTVAL INTO v_id_historia FROM DUAL;

        INSERT INTO SISTEMACITASMEDICAS.tbl_historias_clinicas (
            id_historia, id_cita, diagnostico, notas_medicas, fecha_atencion
        ) VALUES (
            v_id_historia, p_id_cita, p_diagnostico, p_notas, SYSTIMESTAMP
        );

        UPDATE SISTEMACITASMEDICAS.tbl_citas
        SET id_estado = 503
        WHERE id_cita = p_id_cita;

        p_id_historia := v_id_historia;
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

-- -----------------------------------------------------------------------------
-- 3. PKG_CONSULTAS: Listados y filtros mediante SYS_REFCURSOR
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_CONSULTAS AS

    PROCEDURE prc_listar_citas(
        p_id_estado   IN  NUMBER DEFAULT NULL,
        p_id_paciente IN  NUMBER DEFAULT NULL,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_cursor      OUT SYS_REFCURSOR
    );

    PROCEDURE prc_listar_agendas(
        p_id_medico IN  NUMBER DEFAULT NULL,
        p_fecha     IN  DATE DEFAULT NULL,
        p_cursor    OUT SYS_REFCURSOR
    );

    PROCEDURE prc_listar_medicamentos(
        p_cursor OUT SYS_REFCURSOR
    );

    PROCEDURE prc_listar_recetas(
        p_filtro      IN  VARCHAR2 DEFAULT NULL,
        p_id_paciente IN  NUMBER DEFAULT NULL,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_id_historia IN  NUMBER DEFAULT NULL,
        p_cursor      OUT SYS_REFCURSOR
    );

    PROCEDURE prc_listar_auditoria(
        p_accion            IN  VARCHAR2 DEFAULT NULL,
        p_tabla_afectada    IN  VARCHAR2 DEFAULT NULL,
        p_fecha_inicio      IN  DATE DEFAULT NULL,
        p_fecha_fin         IN  DATE DEFAULT NULL,
        p_solo_alerta_stock IN  NUMBER DEFAULT 0,
        p_cursor            OUT SYS_REFCURSOR
    );

END PKG_CONSULTAS;
/

CREATE OR REPLACE PACKAGE BODY SISTEMACITASMEDICAS.PKG_CONSULTAS AS

    PROCEDURE prc_listar_citas(
        p_id_estado   IN  NUMBER DEFAULT NULL,
        p_id_paciente IN  NUMBER DEFAULT NULL,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_cursor      OUT SYS_REFCURSOR
    ) IS
    BEGIN
        OPEN p_cursor FOR
            SELECT c.ID_CITA,
                   c.ID_ESTADO,
                   p_est.VALOR AS ESTADO,
                   p.NOMBRES || ' ' || p.APELLIDOS AS NOMBRE_PACIENTE,
                   m.NOMBRES || ' ' || m.APELLIDOS AS NOMBRE_MEDICO,
                   e.NOMBRE AS ESPECIALIDAD,
                   TO_CHAR(c.FECHA_HORA_INICIO, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA_INICIO,
                   TO_CHAR(c.FECHA_HORA_FIN, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA_FIN,
                   c.ID_PACIENTE,
                   c.ID_MEDICO,
                   CASE
                       WHEN p_tdoc.DESCRIPCION LIKE '[%]%'
                           THEN SUBSTR(p_tdoc.DESCRIPCION, 2, INSTR(p_tdoc.DESCRIPCION, ']') - 2) || ' ' || COALESCE(u_pac.NUMERO_DOCUMENTO, u_pac.USUARIO)
                       ELSE COALESCE(u_pac.NUMERO_DOCUMENTO, u_pac.USUARIO)
                   END AS DOCUMENTO_PACIENTE
            FROM SISTEMACITASMEDICAS.TBL_CITAS c
            JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON c.ID_ESTADO = p_est.ID_PARAMETRO
            JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE
            JOIN SISTEMACITASMEDICAS.TBL_USUARIOS u_pac ON p.ID_USUARIO = u_pac.ID_USUARIO
            LEFT JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_tdoc ON u_pac.ID_TIPO_DOCUMENTO = p_tdoc.ID_PARAMETRO
            JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON c.ID_MEDICO = m.ID_MEDICO
            JOIN SISTEMACITASMEDICAS.TBL_ESPECIALIDADES e ON m.ID_ESPECIALIDAD = e.ID_ESPECIALIDAD
            WHERE (p_id_estado IS NULL OR c.ID_ESTADO = p_id_estado)
              AND (p_id_paciente IS NULL OR c.ID_PACIENTE = p_id_paciente)
              AND (p_id_medico IS NULL OR c.ID_MEDICO = p_id_medico)
            ORDER BY c.FECHA_HORA_INICIO DESC;
    END prc_listar_citas;

    PROCEDURE prc_listar_agendas(
        p_id_medico IN  NUMBER DEFAULT NULL,
        p_fecha     IN  DATE DEFAULT NULL,
        p_cursor    OUT SYS_REFCURSOR
    ) IS
    BEGIN
        OPEN p_cursor FOR
            SELECT a.ID_AGENDA,
                   a.ID_MEDICO,
                   m.NOMBRES || ' ' || m.APELLIDOS AS NOMBRE_MEDICO,
                   e.NOMBRE AS ESPECIALIDAD,
                   a.ID_ESTADO,
                   p_est.VALOR AS ESTADO,
                   TO_CHAR(a.FECHA_HORA_INICIO, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA_INICIO,
                   TO_CHAR(a.FECHA_HORA_FIN, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA_FIN
            FROM SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS a
            JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON a.ID_MEDICO = m.ID_MEDICO
            JOIN SISTEMACITASMEDICAS.TBL_ESPECIALIDADES e ON m.ID_ESPECIALIDAD = e.ID_ESPECIALIDAD
            JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON a.ID_ESTADO = p_est.ID_PARAMETRO
            WHERE (p_id_medico IS NULL OR a.ID_MEDICO = p_id_medico)
              AND (p_fecha IS NULL OR (a.FECHA_HORA_INICIO >= TRUNC(p_fecha) AND a.FECHA_HORA_INICIO < TRUNC(p_fecha) + 1))
            ORDER BY a.FECHA_HORA_INICIO DESC
            FETCH FIRST 200 ROWS ONLY;
    END prc_listar_agendas;

    PROCEDURE prc_listar_medicamentos(
        p_cursor OUT SYS_REFCURSOR
    ) IS
    BEGIN
        OPEN p_cursor FOR
            SELECT m.ID_MEDICAMENTO,
                   m.ID_TIPO_MEDICAMENTO,
                   tm.VALOR AS CATEGORIA,
                   m.NOMBRE,
                   m.DESCRIPCION,
                   m.PRESENTACION,
                   NVL(s.STOCK_DISPONIBLE, 0) AS STOCK_DISPONIBLE,
                   NVL(s.STOCK_MINIMO, 0) AS STOCK_MINIMO
            FROM SISTEMACITASMEDICAS.TBL_MEDICAMENTOS m
            JOIN SISTEMACITASMEDICAS.TBL_TIPOS_MEDICAMENTOS tm ON m.ID_TIPO_MEDICAMENTO = tm.ID_TIPO_MEDICAMENTO
            LEFT JOIN SISTEMACITASMEDICAS.TBL_STOCK_FARMACIA s ON m.ID_MEDICAMENTO = s.ID_MEDICAMENTO
            ORDER BY m.NOMBRE;
    END prc_listar_medicamentos;

    PROCEDURE prc_listar_recetas(
        p_filtro      IN  VARCHAR2 DEFAULT NULL,
        p_id_paciente IN  NUMBER DEFAULT NULL,
        p_id_medico   IN  NUMBER DEFAULT NULL,
        p_id_historia IN  NUMBER DEFAULT NULL,
        p_cursor      OUT SYS_REFCURSOR
    ) IS
        v_filtro VARCHAR2(30) := UPPER(NVL(TRIM(p_filtro), ''));
    BEGIN
        OPEN p_cursor FOR
            SELECT r.ID_RECETA,
                   r.ID_HISTORIA,
                   h.ID_CITA,
                   TO_CHAR(r.FECHA_EMISION, 'YYYY-MM-DD') AS FECHA_EMISION,
                   r.ID_ESTADO AS ID_ESTADO_RECETA,
                   p_est.VALOR AS ESTADO_RECETA,
                   p.NOMBRES || ' ' || p.APELLIDOS AS NOMBRE_PACIENTE,
                   m.NOMBRES || ' ' || m.APELLIDOS AS NOMBRE_MEDICO,
                   d.ID_DETALLE,
                   d.ID_MEDICAMENTO,
                   med.NOMBRE AS NOMBRE_MEDICAMENTO,
                   d.CANTIDAD AS CANTIDAD_RECETADA,
                   d.CANTIDAD_PENDIENTE,
                   d.DESCRIPCION_USO,
                   p_det.VALOR AS ESTADO_DETALLE,
                   NVL(stk.STOCK_DISPONIBLE, 0) AS STOCK_DISPONIBLE
            FROM SISTEMACITASMEDICAS.TBL_RECETAS_MEDICAS r
            JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_est ON r.ID_ESTADO = p_est.ID_PARAMETRO
            JOIN SISTEMACITASMEDICAS.TBL_HISTORIAS_CLINICAS h ON r.ID_HISTORIA = h.ID_HISTORIA
            JOIN SISTEMACITASMEDICAS.TBL_CITAS c ON h.ID_CITA = c.ID_CITA
            JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE
            JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON c.ID_MEDICO = m.ID_MEDICO
            LEFT JOIN SISTEMACITASMEDICAS.TBL_DETALLES_RECETAS d ON r.ID_RECETA = d.ID_RECETA
            LEFT JOIN SISTEMACITASMEDICAS.TBL_MEDICAMENTOS med ON d.ID_MEDICAMENTO = med.ID_MEDICAMENTO
            LEFT JOIN SISTEMACITASMEDICAS.TBL_PARAMETROS p_det ON d.ID_ESTADO = p_det.ID_PARAMETRO
            LEFT JOIN SISTEMACITASMEDICAS.TBL_STOCK_FARMACIA stk ON d.ID_MEDICAMENTO = stk.ID_MEDICAMENTO
            WHERE (p_id_historia IS NULL OR r.ID_HISTORIA = p_id_historia)
              AND (p_id_paciente IS NULL OR c.ID_PACIENTE = p_id_paciente)
              AND (p_id_medico IS NULL OR c.ID_MEDICO = p_id_medico)
              AND (
                    v_filtro IS NULL
                    OR (v_filtro IN ('ALL', 'TODOS') AND r.ID_ESTADO IN (601, 602, 603))
                    OR (v_filtro = 'PARCIALES' AND r.ID_ESTADO = 602)
                    OR (v_filtro = 'COMPLETADAS' AND r.ID_ESTADO = 603)
                    OR (v_filtro = 'EMITIDAS' AND r.ID_ESTADO = 601)
                    OR (v_filtro = 'PENDIENTES' AND r.ID_ESTADO IN (601, 602))
                  )
            ORDER BY r.ID_RECETA DESC, d.ID_DETALLE
            FETCH FIRST 150 ROWS ONLY;
    END prc_listar_recetas;

    PROCEDURE prc_listar_auditoria(
        p_accion            IN  VARCHAR2 DEFAULT NULL,
        p_tabla_afectada    IN  VARCHAR2 DEFAULT NULL,
        p_fecha_inicio      IN  DATE DEFAULT NULL,
        p_fecha_fin         IN  DATE DEFAULT NULL,
        p_solo_alerta_stock IN  NUMBER DEFAULT 0,
        p_cursor            OUT SYS_REFCURSOR
    ) IS
    BEGIN
        IF NVL(p_solo_alerta_stock, 0) = 1 THEN
            OPEN p_cursor FOR
                SELECT ID_LOG,
                       USUARIO_ORACLE,
                       ACCION,
                       TABLA_AFECTADA,
                       DETALLES,
                       TO_CHAR(FECHA_HORA, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA
                FROM SISTEMACITASMEDICAS.LOG_AUDITORIA
                WHERE ACCION = 'ALERTA STOCK'
                ORDER BY ID_LOG DESC
                FETCH FIRST 100 ROWS ONLY;
        ELSE
            OPEN p_cursor FOR
                SELECT ID_LOG,
                       USUARIO_ORACLE,
                       ACCION,
                       TABLA_AFECTADA,
                       DETALLES,
                       TO_CHAR(FECHA_HORA, 'YYYY-MM-DD"T"HH24:MI:SS') AS FECHA_HORA
                FROM SISTEMACITASMEDICAS.LOG_AUDITORIA
                WHERE (p_accion IS NULL OR UPPER(ACCION) = UPPER(TRIM(p_accion)))
                  AND (p_tabla_afectada IS NULL OR UPPER(TABLA_AFECTADA) = UPPER(TRIM(p_tabla_afectada)))
                  AND (p_fecha_inicio IS NULL OR FECHA_HORA >= CAST(TRUNC(p_fecha_inicio) AS TIMESTAMP))
                  AND (p_fecha_fin IS NULL OR FECHA_HORA < CAST(TRUNC(p_fecha_fin) + 1 AS TIMESTAMP))
                ORDER BY ID_LOG DESC
                FETCH FIRST 200 ROWS ONLY;
        END IF;
    END prc_listar_auditoria;

END PKG_CONSULTAS;
/
