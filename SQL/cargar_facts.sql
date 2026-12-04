USE opiniones_dw;
GO

/* ---------------------------------------------------------------------
   Tabla de rechazos 
   --------------------------------------------------------------------- */
IF OBJECT_ID('dbo.fact_rechazo') IS NULL
    CREATE TABLE dbo.fact_rechazo (
        id_rechazo         int         NOT NULL IDENTITY(1,1),
        id_fuente          tinyint     NOT NULL,
        id_registro_origen varchar(60) NOT NULL,
        motivo             varchar(80) NOT NULL,
        fecha_rechazo      datetime    NOT NULL
            CONSTRAINT df_fact_rechazo_fecha DEFAULT (GETDATE()),
        CONSTRAINT pk_fact_rechazo PRIMARY KEY (id_rechazo)
    );
GO

IF OBJECT_ID('dbo.lexico_sentimiento') IS NULL
    CREATE TABLE dbo.lexico_sentimiento (
        palabra  varchar(40) NOT NULL,
        etiqueta varchar(10) NOT NULL,
        CONSTRAINT pk_lexico_sentimiento PRIMARY KEY (palabra)
    );
GO

MERGE dbo.lexico_sentimiento AS t
USING (VALUES
    ('mala',         'Negativo'),
    ('rompi',        'Negativo'),
    ('tard',         'Negativo'),
    ('da_ado',       'Negativo'),   
    ('p_sim',        'Negativo'),   
    ('no cumple',    'Negativo'),
    ('insatisfecho', 'Negativo'),
    ('no funciona',  'Negativo'),
    ('decepcion',    'Negativo'),
    ('encanta',      'Positivo'),
    ('excelente',    'Positivo'),
    ('superior',     'Positivo'),
    ('contento',     'Positivo'),
    ('recomiendo',   'Positivo'),
    ('gran relaci',  'Positivo'),
    ('perfecto',     'Positivo'),
    ('satisfecho',   'Positivo')
) AS s (palabra, etiqueta)
    ON t.palabra = s.palabra
WHEN MATCHED AND t.etiqueta <> s.etiqueta THEN
    UPDATE SET t.etiqueta = s.etiqueta
WHEN NOT MATCHED BY TARGET THEN
    INSERT (palabra, etiqueta) VALUES (s.palabra, s.etiqueta);
GO

CREATE OR ALTER PROCEDURE dbo.usp_CargarFacts
    @ClienteDesconocidoComoAnonimo bit = 1
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @f_enc tinyint = (SELECT id_fuente FROM dbo.dim_fuente WHERE tipo_origen = 'CSV'),
            @f_res tinyint = (SELECT id_fuente FROM dbo.dim_fuente WHERE tipo_origen = 'BD relacional'),
            @f_soc tinyint = (SELECT id_fuente FROM dbo.dim_fuente WHERE tipo_origen = 'API REST');

    IF @f_enc IS NULL OR @f_res IS NULL OR @f_soc IS NULL
        THROW 50001, 'Faltan filas en dim_fuente. Ejecute primero usp_CargarDimensiones.', 1;

    /* Origen unificado */
    CREATE TABLE #origen (
        id_fuente     tinyint,
        id_registro   varchar(60)  COLLATE DATABASE_DEFAULT,
        cod_cliente   varchar(40)  COLLATE DATABASE_DEFAULT NULL,
        cod_producto  varchar(30)  COLLATE DATABASE_DEFAULT NULL,
        fecha         date NULL,
        calif_raw     int  NULL,
        clasificacion varchar(10)  COLLATE DATABASE_DEFAULT NULL,
        comentario    varchar(max) COLLATE DATABASE_DEFAULT NULL
    );

    -- Encuestas 
    INSERT INTO #origen (id_fuente, id_registro, cod_cliente, cod_producto, fecha, calif_raw, clasificacion, comentario)
    SELECT @f_enc,
           CAST(s.id_opinion AS varchar(60)),
           NULLIF(LTRIM(RTRIM(s.id_cliente)), ''),
           NULLIF(LTRIM(RTRIM(s.id_producto)), ''),
           s.fecha,
           s.puntaje_satisfaccion,
           CASE LEFT(LTRIM(s.clasificacion), 3)
                WHEN 'Pos' THEN 'Positivo' WHEN 'Neg' THEN 'Negativo' WHEN 'Neu' THEN 'Neutro' END,
           s.comentario
    FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id_opinion
                                       ORDER BY fecha_extraccion DESC, id_staging DESC) AS rn
          FROM stg.encuesta_interna) AS s
    WHERE s.rn = 1;

    -- Resenas web
    INSERT INTO #origen (id_fuente, id_registro, cod_cliente, cod_producto, fecha, calif_raw, clasificacion, comentario)
    SELECT @f_res,
           CAST(s.id_review AS varchar(60)),
           NULLIF(LTRIM(RTRIM(s.id_cliente)), ''),
           NULLIF(LTRIM(RTRIM(s.id_producto)), ''),
           s.fecha,
           s.rating,
           NULL,
           s.comentario
    FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id_review
                                       ORDER BY fecha_extraccion DESC, id_staging DESC) AS rn
          FROM stg.resena_web) AS s
    WHERE s.rn = 1;

    INSERT INTO #origen (id_fuente, id_registro, cod_cliente, cod_producto, fecha, calif_raw, clasificacion, comentario)
    SELECT @f_soc,
           CAST(s.id_comment AS varchar(60)),
           CASE WHEN k.c LIKE '[A-Za-z]%'
                THEN COALESCE(CAST(TRY_CAST(SUBSTRING(k.c, 2, 20) AS int) AS varchar(40)), k.c)
                ELSE k.c END,
           CASE WHEN k.p LIKE '[A-Za-z]%'
                THEN COALESCE(CAST(TRY_CAST(SUBSTRING(k.p, 2, 20) AS int) AS varchar(30)), k.p)
                ELSE k.p END,
           s.fecha,
           NULL,
           CASE WHEN EXISTS (SELECT 1 FROM dbo.lexico_sentimiento AS l
                             WHERE l.etiqueta = 'Negativo' AND s.comentario LIKE '%' + l.palabra + '%')
                     THEN 'Negativo'
                WHEN EXISTS (SELECT 1 FROM dbo.lexico_sentimiento AS l
                             WHERE l.etiqueta = 'Positivo' AND s.comentario LIKE '%' + l.palabra + '%')
                     THEN 'Positivo'
                ELSE 'Neutro' END,
           s.comentario
    FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id_comment
                                       ORDER BY fecha_extraccion DESC, id_staging DESC) AS rn
          FROM stg.comentario_social) AS s
    CROSS APPLY (SELECT NULLIF(LTRIM(RTRIM(s.id_cliente)), '')  AS c,
                        NULLIF(LTRIM(RTRIM(s.id_producto)), '') AS p) AS k
    WHERE s.rn = 1;

    /*  Candidatas: solo las que aun no estan en el fact, con su validacion */
    SELECT o.id_fuente,
           o.id_registro,
           o.comentario,
           o.calif_raw,
           o.clasificacion,
           t.id_tiempo,
           p.id_producto,
           ISNULL(c.id_cliente, a.id_cliente) AS id_cliente,
           CASE
               WHEN t.id_tiempo IS NULL
                    THEN 'Fecha ausente o fuera de dim_tiempo'
               WHEN o.cod_producto IS NULL
                    THEN 'Producto vacio'
               WHEN p.id_producto IS NULL
                    THEN 'Producto no existe en dim_producto'
               WHEN o.cod_cliente IS NOT NULL AND c.id_cliente IS NULL AND @ClienteDesconocidoComoAnonimo = 0
                    THEN 'Cliente no existe en dim_cliente'
               WHEN o.calif_raw IS NOT NULL AND o.calif_raw NOT BETWEEN 1 AND 5
                    THEN 'Calificacion fuera de rango'
               WHEN ISNULL(c.id_cliente, a.id_cliente) IS NULL
                    THEN 'Cliente ANONIMO no existe en dim_cliente'
           END AS motivo
    INTO #cand
    FROM #origen AS o
    LEFT JOIN dbo.dim_tiempo   AS t ON t.fecha = o.fecha
    LEFT JOIN dbo.dim_producto AS p ON p.codigo_producto = o.cod_producto
    LEFT JOIN dbo.dim_cliente  AS c ON c.codigo_cliente = o.cod_cliente
    LEFT JOIN dbo.dim_cliente  AS a ON a.codigo_cliente = 'ANONIMO'
    WHERE NOT EXISTS (SELECT 1
                      FROM dbo.fact_opinion AS f
                      WHERE f.id_fuente = o.id_fuente
                        AND f.id_registro_origen = o.id_registro);

    /* Rechazos (se recalculan en cada ejecucion) */
    DELETE FROM dbo.fact_rechazo;

    INSERT INTO dbo.fact_rechazo (id_fuente, id_registro_origen, motivo)
    SELECT id_fuente, id_registro, motivo
    FROM #cand
    WHERE motivo IS NOT NULL;

    /*Carga de los facts validos */
    CREATE TABLE #ins (id_fuente tinyint);

    INSERT INTO dbo.fact_opinion
        (id_tiempo, id_producto, id_cliente, id_fuente, id_sentimiento, id_evento,
         calificacion, puntaje_sentimiento, es_satisfecho, cantidad_comentarios,
         comentario_texto, id_registro_origen)
    OUTPUT inserted.id_fuente INTO #ins (id_fuente)
    SELECT c.id_tiempo,
           c.id_producto,
           c.id_cliente,
           c.id_fuente,
           s.id_sentimiento,
           NULL,
           CAST(c.calif_raw AS decimal(3,1)),
           CASE WHEN c.calif_raw IS NOT NULL
                THEN CAST((c.calif_raw - 3) / 2.0 AS decimal(4,3)) END,
           CASE WHEN e.etiqueta = 'Positivo' THEN 1 ELSE 0 END,
           1,
           c.comentario,
           c.id_registro
    FROM #cand AS c
    CROSS APPLY (SELECT CASE WHEN c.calif_raw >= 4 THEN 'Positivo'
                             WHEN c.calif_raw <= 2 THEN 'Negativo'
                             WHEN c.calif_raw = 3  THEN 'Neutro'
                             ELSE ISNULL(c.clasificacion, 'Neutro') END AS etiqueta) AS e
    JOIN dbo.dim_sentimiento AS s ON s.etiqueta = e.etiqueta
    WHERE c.motivo IS NULL;

    /* 5) Resumen por fuente  */
    SELECT fu.nombre_fuente                                                    AS fuente,
           (SELECT COUNT(*) FROM #origen AS o WHERE o.id_fuente = fu.id_fuente) AS unicas_en_staging,
           (SELECT COUNT(*) FROM #ins    AS i WHERE i.id_fuente = fu.id_fuente) AS nuevas_en_esta_ejecucion,
           (SELECT COUNT(*) FROM dbo.fact_opinion AS f WHERE f.id_fuente = fu.id_fuente) AS total_en_fact,
           (SELECT COUNT(*) FROM dbo.fact_rechazo AS r WHERE r.id_fuente = fu.id_fuente) AS rechazadas
    FROM dbo.dim_fuente AS fu
    ORDER BY fu.id_fuente;

END
GO

SELECT f.nombre_fuente AS fuente, s.etiqueta, COUNT(*) AS total
FROM dbo.fact_opinion o
JOIN dbo.dim_fuente f ON f.id_fuente = o.id_fuente
JOIN dbo.dim_sentimiento s ON s.id_sentimiento = o.id_sentimiento
GROUP BY f.nombre_fuente, s.etiqueta ORDER BY 1, 2;

Exec dbo.usp_CargarFacts;

SELECT TOP 10 * FROM dbo.fact_opinion ORDER BY id_opinion;

SELECT fu.nombre_fuente, r.motivo, COUNT(*) AS total
FROM dbo.fact_rechazo r
JOIN dbo.dim_fuente fu ON fu.id_fuente = r.id_fuente
GROUP BY fu.nombre_fuente, r.motivo ORDER BY 1, 2;

SELECT f.nombre_fuente AS fuente, COUNT(*) AS opiniones_anonimas
FROM dbo.fact_opinion o
JOIN dbo.dim_cliente c ON c.id_cliente = o.id_cliente
JOIN dbo.dim_fuente f ON f.id_fuente = o.id_fuente
WHERE c.codigo_cliente = 'ANONIMO'
GROUP BY f.nombre_fuente ORDER BY 1;

SELECT COUNT(*) AS total_facts,
       COUNT(DISTINCT CONCAT(id_fuente, '|', id_registro_origen)) AS combinaciones_unicas
FROM dbo.fact_opinion;