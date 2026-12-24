using System.Net;
using Microsoft.AspNetCore.Mvc.Testing;
using Xunit;

namespace Kerass.IntegrationTests;

// WebApplicationFactory arranca la API real en memoria, sin abrir ningún puerto.
public sealed class HealthTests(WebApplicationFactory<Program> factory) : IClassFixture<WebApplicationFactory<Program>>
{
    [Fact]
    public async Task Live_responde_200_cuando_la_api_esta_en_marcha()
    {
        using var client = factory.CreateClient();

        using var response = await client.GetAsync("/health/live", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("Healthy", await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task Una_ruta_inexistente_responde_404()
    {
        using var client = factory.CreateClient();

        using var response = await client.GetAsync("/no-existe", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }

    [Fact]
    public async Task Live_rechaza_POST_con_405()
    {
        using var client = factory.CreateClient();

        using var response = await client.PostAsync("/health/live", content: null, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.MethodNotAllowed, response.StatusCode);
    }
}
