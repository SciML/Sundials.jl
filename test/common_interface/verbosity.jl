using Sundials, SciMLLogging, Test
import ODEProblemLibrary: prob_ode_linear

prob = prob_ode_linear

# Default (Standard preset) — should work without warnings
sol = solve(prob, CVODE_BDF())
@test sol.retcode == ReturnCode.Success

# Explicit Standard preset
sol = solve(prob, CVODE_BDF(), verbose = SciMLLogging.Standard())
@test sol.retcode == ReturnCode.Success

# Explicit None preset — no output
sol = solve(prob, CVODE_BDF(), verbose = SciMLLogging.None())
@test sol.retcode == ReturnCode.Success

# Bool true — maps to DEVerbosity(Standard)
sol = solve(prob, CVODE_BDF(), verbose = true)
@test sol.retcode == ReturnCode.Success

# Bool false — maps to DEVerbosity(None)
sol = solve(prob, CVODE_BDF(), verbose = false)
@test sol.retcode == ReturnCode.Success

# ARKODE
sol = solve(prob, ARKODE(), verbose = false)
@test sol.retcode == ReturnCode.Success

# IDA
function robertson(out, du, u, _, _)
    out[1] = -0.04u[1] + 1.0e4 * u[2] * u[3] - du[1]
    out[2] = +0.04u[1] - 3.0e7 * u[2]^2 - 1.0e4 * u[2] * u[3] - du[2]
    return out[3] = u[1] + u[2] + u[3] - 1.0
end
dae_prob = DAEProblem(
    robertson, [-0.04, 0.04, 0.0], [1.0, 0.0, 0.0], (0.0, 1.0e5),
    differential_vars = [true, true, false]
)
sol = solve(dae_prob, IDA(), verbose = false)
@test sol.retcode == ReturnCode.Success

@testset "Ignored solver keywords" begin
    function decay!(du, u, p, t)
        du[1] = -u[1]
        return nothing
    end
    function decay_residual!(res, du, u, p, t)
        res[1] = du[1] + u[1]
        return nothing
    end
    ode = ODEProblem(decay!, [1.0], (0.0, 1.0))
    dae = DAEProblem(decay_residual!, [-1.0], [1.0], (0.0, 1.0))
    @testset "$alg" for (problem, alg) in ((ode, CVODE_BDF()), (ode, ARKODE()), (dae, IDA()))
        opts = (; abstol = 1.0e-10, reltol = 1.0e-8)
        control = solve(problem, alg; opts...)
        @test control.retcode == ReturnCode.Success
        @test only(control.u[end]) ≈ exp(-1.0) rtol = 1.0e-6
        checked = @test_logs (:warn, r"The isoutofdomain argument is ignored") solve(
            problem, alg; opts...,
            isoutofdomain = (u, p, t) -> error("ignored keyword was called")
        )
        @test checked.retcode == ReturnCode.Success
        @test checked.u[end] == control.u[end]
    end
end
