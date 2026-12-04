using Etl.Aplicacion.Interfaces;
using Etl.Infraestructura.Configuracion;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using System.Data;

namespace Etl.Infraestructura.Staging;

public class CargadorFacts : ICargadorFacts
{
    private readonly OpcionesStaging _opciones;
    private readonly ILogger<CargadorFacts> _logger;

    public CargadorFacts(IOptions<OpcionesStaging> opciones, ILogger<CargadorFacts> logger)
    {
        _opciones = opciones.Value;
        _logger = logger;
    }

    public async Task<IReadOnlyList<ResumenFacts>> CargarAsync(CancellationToken ct = default)
    {
        var resumen = new List<ResumenFacts>();

        await using var conexion = new SqlConnection(_opciones.CadenaConexion);
        await conexion.OpenAsync(ct);

        await using var comando = new SqlCommand("dbo.usp_CargarFacts", conexion)
        {
            CommandType = CommandType.StoredProcedure,
            CommandTimeout = 120
        };

        await using var lector = await comando.ExecuteReaderAsync(ct);
        while (await lector.ReadAsync(ct))
            resumen.Add(new ResumenFacts(
                lector.GetString(0),
                lector.GetInt32(1),
                lector.GetInt32(2),
                lector.GetInt32(3),
                lector.GetInt32(4)));

        _logger.LogInformation("Carga de facts terminada ({Total} fuentes)", resumen.Count);
        return resumen;
    }
}