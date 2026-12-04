using Etl.Aplicacion.Servicios;
using Etl.Aplicacion.Interfaces;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace Etl.Worker
{
    public class ServicioExtraccion : BackgroundService
    {
        private readonly IServiceScopeFactory _fabricaScopes;
        private readonly IHostApplicationLifetime _ciclo;
        private readonly IConfiguration _configuracion;
        private readonly ILogger<ServicioExtraccion> _logger;

        public ServicioExtraccion(IServiceScopeFactory fabricaScopes, IHostApplicationLifetime ciclo,
                                  IConfiguration configuracion, ILogger<ServicioExtraccion> logger)
        {
            _fabricaScopes = fabricaScopes;
            _ciclo = ciclo;
            _configuracion = configuracion;
            _logger = logger;
        }

        protected override async Task ExecuteAsync(CancellationToken stoppingToken)
        {
            int intervaloMinutos = _configuracion.GetValue<int>("Worker:IntervaloMinutos");

            try
            {
                do
                {
                    //Extraccion
                    using var scope = _fabricaScopes.CreateScope();
                    var orquestador = scope.ServiceProvider.GetRequiredService<OrquestadorExtraccion>();
                    var resultados = await orquestador.EjecutarAsync(stoppingToken);

                    foreach (var r in resultados)
                    {
                        if (r.Exitoso)
                            _logger.LogInformation("{Fuente}: {Registros} registros en {Segundos:F2} s",
                                r.Fuente, r.RegistrosCargados, r.Duracion.TotalSeconds);
                        else
                            _logger.LogError("{Fuente}: FALLÓ ({Error})", r.Fuente, r.Error);
                    }

                    //Dimensiones
                    var cargador = scope.ServiceProvider.GetRequiredService<ICargadorDimensiones>();
                    try
                    {
                        var conteos = await cargador.CargarAsync(stoppingToken);
                        foreach (var (tabla, filas) in conteos)
                            _logger.LogInformation("Dimension {Tabla} : {Filas} filas", tabla, filas);
                    }
                    catch (Exception ex) when (ex is not OperationCanceledException)
                    {
                        _logger.LogError(ex, "Fallo la carga de dimensiones");
                    }

                    //Facts
                    var cargadorFacts = scope.ServiceProvider.GetRequiredService<ICargadorFacts>();
                    try
                    {
                        var facts = await cargadorFacts.CargarAsync(stoppingToken);
                        foreach (var f in facts)
                            _logger.LogInformation(
                                "Fact {Fuente}: {Unicas} únicas, {Nuevas} nuevas, {Total} en fact, {Rechazadas} rechazadas",
                                f.Fuente, f.UnicasEnStaging, f.Nuevas, f.TotalEnFact, f.Rechazadas);
                    }
                    catch (Exception ex) when (ex is not OperationCanceledException)
                    {
                        _logger.LogError(ex, "Fallo la carga de facts");
                    }

                    if (intervaloMinutos <= 0) break;
                    await Task.Delay(TimeSpan.FromMinutes(intervaloMinutos), stoppingToken);
                }
                while (!stoppingToken.IsCancellationRequested);
            }
            catch (OperationCanceledException)
            {
                _logger.LogInformation("Servicio detenido.");
            }

            if (intervaloMinutos <= 0)
                _ciclo.StopApplication();


        }
    }
    
}

