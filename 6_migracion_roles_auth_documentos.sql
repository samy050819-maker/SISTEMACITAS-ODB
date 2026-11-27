-- ============================================================================
-- 6_migracion_roles_auth_documentos.sql
-- Migración integral para autenticación web, registro con tipo/número de
-- identificación, rol Recepcionista (105), secuencias, PKG_USUARIOS y VPD
-- actualizado para los 5 roles del sistema.
-- ============================================================================
-- Ejecutar conectado como SISTEMACITASMEDICAS.
-- ============================================================================

SET SERVEROUTPUT ON;

-- ----------------------------------------------------------------------------
-- 1. Nuevo rol en TBL_PARAMETROS: 105 = Recepcionista
-- ----------------------------------------------------------------------------
MERGE INTO SISTEMACITASMEDICAS.TBL_PARAMETROS p
USING (
    SELECT 105 AS id_parametro,
           15  AS id_tipo,
           'TIPO_ENTIDAD' AS nombre,
           'Recepcionista' AS valor,
           '[REC] Usuario encargado de recepción, agendamiento y cancelación de citas' AS descripcion
    FROM DUAL
) src
ON (p.ID_PARAMETRO = src.id_parametro)
WHEN MATCHED THEN
    UPDATE SET p.ID_TIPO = src.id_tipo,
               p.NOMBRE = src.nombre,
               p.VALOR = src.valor,
               p.DESCRIPCION = src.descripcion
WHEN NOT MATCHED THEN
    INSERT (ID_PARAMETRO, ID_TIPO, NOMBRE, VALOR, DESCRIPCION)
    VALUES (src.id_parametro, src.id_tipo, src.nombre, src.valor, src.descripcion);

COMMIT;

-- ----------------------------------------------------------------------------
-- 2. Agregar ID_TIPO_DOCUMENTO y NUMERO_DOCUMENTO a TBL_USUARIOS
--    y migrar el documento actual de los pacientes existentes (101)
-- ----------------------------------------------------------------------------
DECLARE
    v_cnt NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_cnt
    FROM USER_TAB_COLUMNS
    WHERE TABLE_NAME = 'TBL_USUARIOS' AND COLUMN_NAME = 'ID_TIPO_DOCUMENTO';

    IF v_cnt = 0 THEN
        EXECUTE IMMEDIATE 'ALTER TABLE SISTEMACITASMEDICAS.TBL_USUARIOS ADD (ID_TIPO_DOCUMENTO NUMBER(6))';
    END IF;

    SELECT COUNT(*) INTO v_cnt
    FROM USER_TAB_COLUMNS
    WHERE TABLE_NAME = 'TBL_USUARIOS' AND COLUMN_NAME = 'NUMERO_DOCUMENTO';

    IF v_cnt = 0 THEN
        EXECUTE IMMEDIATE 'ALTER TABLE SISTEMACITASMEDICAS.TBL_USUARIOS ADD (NUMERO_DOCUMENTO VARCHAR2(30))';
    END IF;
END;
/

-- Migrar cédulas actuales de pacientes (donde USUARIO contenía la cédula)
UPDATE SISTEMACITASMEDICAS.TBL_USUARIOS
SET ID_TIPO_DOCUMENTO = 901,
    NUMERO_DOCUMENTO  = TRIM(USUARIO)
WHERE ID_ENTIDAD = 101
  AND NUMERO_DOCUMENTO IS NULL;

COMMIT;

-- Agregar constraints de integridad para documento en TBL_USUARIOS
DECLARE
    v_cnt NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_cnt FROM USER_CONSTRAINTS WHERE CONSTRAINT_NAME = 'FK_USU_TIPO_DOC';
    IF v_cnt = 0 THEN
        EXECUTE IMMEDIATE 'ALTER TABLE SISTEMACITASMEDICAS.TBL_USUARIOS ADD CONSTRAINT FK_USU_TIPO_DOC FOREIGN KEY (ID_TIPO_DOCUMENTO) REFERENCES SISTEMACITASMEDICAS.TBL_PARAMETROS(ID_PARAMETRO)';
    END IF;

    SELECT COUNT(*) INTO v_cnt FROM USER_CONSTRAINTS WHERE CONSTRAINT_NAME = 'CHK_USU_DOC_PAR';
    IF v_cnt = 0 THEN
        EXECUTE IMMEDIATE 'ALTER TABLE SISTEMACITASMEDICAS.TBL_USUARIOS ADD CONSTRAINT CHK_USU_DOC_PAR CHECK ((ID_TIPO_DOCUMENTO IS NULL AND NUMERO_DOCUMENTO IS NULL) OR (ID_TIPO_DOCUMENTO IS NOT NULL AND NUMERO_DOCUMENTO IS NOT NULL))';
    END IF;

    SELECT COUNT(*) INTO v_cnt FROM USER_CONSTRAINTS WHERE CONSTRAINT_NAME = 'UQ_USUARIO_DOCUMENTO';
    IF v_cnt = 0 THEN
        EXECUTE IMMEDIATE 'ALTER TABLE SISTEMACITASMEDICAS.TBL_USUARIOS ADD CONSTRAINT UQ_USUARIO_DOCUMENTO UNIQUE (ID_TIPO_DOCUMENTO, NUMERO_DOCUMENTO)';
    END IF;
END;
/

-- ----------------------------------------------------------------------------
-- 3. Crear tabla TBL_RECEPCIONISTAS para el rol 105
-- ----------------------------------------------------------------------------
DECLARE
    v_cnt NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_cnt FROM USER_TABLES WHERE TABLE_NAME = 'TBL_RECEPCIONISTAS';
    IF v_cnt = 0 THEN
        EXECUTE IMMEDIATE '
            CREATE TABLE SISTEMACITASMEDICAS.TBL_RECEPCIONISTAS (
                ID_RECEPCIONISTA NUMBER(6)     NOT NULL,
                ID_USUARIO       NUMBER(6)     NOT NULL,
                NOMBRES          VARCHAR2(50)  NOT NULL,
                APELLIDOS        VARCHAR2(50)  NOT NULL,
                TELEFONO         VARCHAR2(20),
                CORREO           VARCHAR2(100),
                CONSTRAINT PK_RECEPCIONISTA  PRIMARY KEY (ID_RECEPCIONISTA),
                CONSTRAINT FK_REC_USUARIO    FOREIGN KEY (ID_USUARIO) REFERENCES SISTEMACITASMEDICAS.TBL_USUARIOS(ID_USUARIO),
                CONSTRAINT UQ_REC_USUARIO    UNIQUE (ID_USUARIO),
                CONSTRAINT UQ_REC_CORREO     UNIQUE (CORREO)
            )';
    END IF;
END;
/

-- ----------------------------------------------------------------------------
-- 4. Crear secuencias para registros concurrentes seguros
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
    crear_seq_si_no_existe('SEQ_TBL_USUARIOS',       'TBL_USUARIOS',       'ID_USUARIO');
    crear_seq_si_no_existe('SEQ_TBL_PACIENTES',      'TBL_PACIENTES',      'ID_PACIENTE');
    crear_seq_si_no_existe('SEQ_TBL_MEDICOS',        'TBL_MEDICOS',        'ID_MEDICO');
    crear_seq_si_no_existe('SEQ_TBL_FARMACEUTICOS',  'TBL_FARMACEUTICOS',  'ID_FARMACEUTICO');
    crear_seq_si_no_existe('SEQ_TBL_RECEPCIONISTAS', 'TBL_RECEPCIONISTAS', 'ID_RECEPCIONISTA');
    crear_seq_si_no_existe('SEQ_LOG_AUDITORIA',      'LOG_AUDITORIA',      'ID_LOG');
END;
/

-- ----------------------------------------------------------------------------
-- 5. Paquete PKG_USUARIOS: Registro público de pacientes y gestión de staff
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PACKAGE SISTEMACITASMEDICAS.PKG_USUARIOS AS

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

CREATE OR REPLACE PACKAGE BODY SISTEMACITASMEDICAS.PKG_USUARIOS AS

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
            RAISE_APPLICATION_ERROR(-20019, 'ERROR: Tipo de documento, número de documento, usuario, contraseña, nombres y apellidos son obligatorios.');
        END IF;

        -- Validar tipo de documento (901-906)
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
        WHERE ID_PARAMETRO = p_id_tipo_documento AND NOMBRE = 'TIPO_DOCUMENTO';
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20020, 'ERROR: El tipo de documento especificado no es válido.');
        END IF;

        -- Validar género (301-303) si viene informado
        IF p_id_genero IS NOT NULL THEN
            SELECT COUNT(*) INTO v_cnt
            FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
            WHERE ID_PARAMETRO = p_id_genero AND NOMBRE = 'GENERO';
            IF v_cnt = 0 THEN
                RAISE_APPLICATION_ERROR(-20021, 'ERROR: El género especificado no es válido.');
            END IF;
        END IF;

        -- Validar unicidad de USUARIO
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_USUARIOS
        WHERE UPPER(USUARIO) = UPPER(v_user);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20022, 'ERROR: El nombre de usuario ya está registrado.');
        END IF;

        -- Validar unicidad de (ID_TIPO_DOCUMENTO, NUMERO_DOCUMENTO)
        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_USUARIOS
        WHERE ID_TIPO_DOCUMENTO = p_id_tipo_documento
          AND UPPER(NUMERO_DOCUMENTO) = UPPER(v_doc);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20023, 'ERROR: Ya existe un usuario registrado con ese tipo y número de documento.');
        END IF;

        -- Validar unicidad de correo en TBL_PACIENTES si viene informado
        IF v_correo IS NOT NULL THEN
            SELECT COUNT(*) INTO v_cnt
            FROM SISTEMACITASMEDICAS.TBL_PACIENTES
            WHERE LOWER(CORREO) = v_correo;
            IF v_cnt > 0 THEN
                RAISE_APPLICATION_ERROR(-20024, 'ERROR: El correo electrónico ya se encuentra registrado.');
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
            RAISE_APPLICATION_ERROR(-20025, 'ERROR: Tipo de entidad inválido para personal (permitidos: 102, 103, 104, 105).');
        END IF;

        IF p_id_tipo_documento IS NULL OR v_doc IS NULL OR v_user IS NULL OR p_contrasena IS NULL THEN
            RAISE_APPLICATION_ERROR(-20019, 'ERROR: Tipo de documento, número de documento, usuario y contraseña son obligatorios.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_PARAMETROS
        WHERE ID_PARAMETRO = p_id_tipo_documento AND NOMBRE = 'TIPO_DOCUMENTO';
        IF v_cnt = 0 THEN
            RAISE_APPLICATION_ERROR(-20020, 'ERROR: El tipo de documento especificado no es válido.');
        END IF;

        SELECT COUNT(*) INTO v_cnt FROM SISTEMACITASMEDICAS.TBL_USUARIOS WHERE UPPER(USUARIO) = UPPER(v_user);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20022, 'ERROR: El nombre de usuario ya está registrado.');
        END IF;

        SELECT COUNT(*) INTO v_cnt
        FROM SISTEMACITASMEDICAS.TBL_USUARIOS
        WHERE ID_TIPO_DOCUMENTO = p_id_tipo_documento AND UPPER(NUMERO_DOCUMENTO) = UPPER(v_doc);
        IF v_cnt > 0 THEN
            RAISE_APPLICATION_ERROR(-20023, 'ERROR: Ya existe un usuario registrado con ese tipo y número de documento.');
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
                RAISE_APPLICATION_ERROR(-20026, 'ERROR: Para médicos se requiere especialidad, tarjeta profesional, nombres y apellidos.');
            END IF;
            SELECT SISTEMACITASMEDICAS.SEQ_TBL_MEDICOS.NEXTVAL INTO p_id_perfil FROM DUAL;
            INSERT INTO SISTEMACITASMEDICAS.TBL_MEDICOS (
                ID_MEDICO, ID_USUARIO, ID_ESPECIALIDAD, TARJETA_PROFESIONAL, NOMBRES, APELLIDOS, TELEFONO, CORREO
            ) VALUES (
                p_id_perfil, p_id_usuario, p_id_especialidad, v_tp, TRIM(p_nombres), TRIM(p_apellidos), TRIM(p_telefono), v_correo
            );
        ELSIF p_id_entidad = 103 THEN
            IF v_tp IS NULL OR TRIM(p_nombres) IS NULL OR TRIM(p_apellidos) IS NULL THEN
                RAISE_APPLICATION_ERROR(-20027, 'ERROR: Para farmacéuticos se requiere tarjeta profesional, nombres y apellidos.');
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
            RAISE_APPLICATION_ERROR(-20029, 'ERROR: Estado de usuario inválido.');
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

-- ----------------------------------------------------------------------------
-- 6. Corregir función VPD FN_FILTRO_HISTORIAS_MEDICO (HU07)
--    TBL_HISTORIAS_CLINICAS se filtra vía ID_CITA -> TBL_CITAS
--    Roles:
--      104 (Administrador) -> ve todas
--      102 (Médico)        -> solo historias de sus propias citas
--      101 (Paciente)      -> solo historias de sus propias citas
--      103 (Farmacéutico) y 105 (Recepcionista) -> bloqueado (1=0)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION SISTEMACITASMEDICAS.FN_FILTRO_HISTORIAS_MEDICO (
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

        -- Administrador (104): acceso sin restricción
        IF v_id_entidad = 104 THEN
            RETURN NULL;
        END IF;

        -- Médico (102): solo historias clínicas asociadas a sus citas
        IF v_id_entidad = 102 THEN
            RETURN 'ID_CITA IN ('
                || 'SELECT c.ID_CITA FROM SISTEMACITASMEDICAS.TBL_CITAS c '
                || 'JOIN SISTEMACITASMEDICAS.TBL_MEDICOS m ON c.ID_MEDICO = m.ID_MEDICO '
                || 'JOIN SISTEMACITASMEDICAS.TBL_USUARIOS u ON m.ID_USUARIO = u.ID_USUARIO '
                || 'WHERE UPPER(u.USUARIO) = UPPER(SYS_CONTEXT(''USERENV'', ''CLIENT_IDENTIFIER''))'
                || ')';
        END IF;

        -- Paciente (101): solo sus propias historias clínicas
        IF v_id_entidad = 101 THEN
            RETURN 'ID_CITA IN ('
                || 'SELECT c.ID_CITA FROM SISTEMACITASMEDICAS.TBL_CITAS c '
                || 'JOIN SISTEMACITASMEDICAS.TBL_PACIENTES p ON c.ID_PACIENTE = p.ID_PACIENTE '
                || 'JOIN SISTEMACITASMEDICAS.TBL_USUARIOS u ON p.ID_USUARIO = u.ID_USUARIO '
                || 'WHERE UPPER(u.USUARIO) = UPPER(SYS_CONTEXT(''USERENV'', ''CLIENT_IDENTIFIER''))'
                || ')';
        END IF;

        -- Farmacéutico (103), Recepcionista (105) o usuario desconocido: sin acceso
        RETURN '1=0';
    END IF;

    -- Fallback para consultas directas como owner del esquema en SQL*Plus/SQL Developer
    IF v_session_user = 'SISTEMACITASMEDICAS' THEN
        RETURN NULL;
    END IF;

    RETURN '1=0';
END FN_FILTRO_HISTORIAS_MEDICO;
/

-- ============================================================================
-- OPCIONAL (ejecutar como SYS si la rúbrica exige roles nativos de Oracle BD):
--   CREATE ROLE ROLE_MEDICO;
--   CREATE ROLE ROLE_RECEPCION;
--   GRANT SELECT, INSERT ON SISTEMACITASMEDICAS.TBL_HISTORIAS_CLINICAS TO ROLE_MEDICO;
--   GRANT SELECT, INSERT, UPDATE ON SISTEMACITASMEDICAS.TBL_CITAS TO ROLE_RECEPCION;
--   GRANT SELECT ON SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS TO ROLE_RECEPCION;
-- ============================================================================
