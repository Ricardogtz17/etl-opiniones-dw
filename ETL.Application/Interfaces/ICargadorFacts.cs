using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace Etl.Aplicacion.Interfaces
{
    public record ResumenFacts(string Fuente, int UnicasEnStaging, int Nuevas, int TotalEnFact, int Rechazadas);
    public interface ICargadorFacts
    {
        Task<IReadOnlyList<ResumenFacts>> CargarAsync (CancellationToken ct = default);
    }
}
