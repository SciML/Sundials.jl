using Sundials, Test
import ODEProblemLibrary: prob_ode_linear, prob_ode_2Dlinear

prob = prob_ode_2Dlinear
integrator = init(prob, CVODE_BDF())
step!(integrator)
integrator(integrator.t, Val{1})

for i in integrator
    @info i.t
end

integrator.t == 1.0
step!(integrator)
integrator.t > 1.0

reinit!(integrator)
solve!(integrator)
u1 = copy(integrator.u)
reinit!(integrator)
solve!(integrator)
u2 = copy(integrator.u)
@test u1 != vec(prob.u0)
@test u1 == u2

@testset "Restart saveat schedule" begin
    stationary!(du, u, p, t) = fill!(du, 0)
    residual!(r, du, u, p, t) = copyto!(r, du)
    ode = ODEProblem(stationary!, [1.0], (0.0, 1.0))
    dae = DAEProblem(residual!, [0.0], [1.0], (0.0, 1.0); differential_vars = [true])
    for (prob, alg) in ((ode, CVODE_BDF()), (ode, ARKODE()), (ode, ARKODE(Sundials.Explicit())), (dae, IDA()))
        default = init(prob, alg)
        reinit!(default; erase_sol = true)
        @test isempty(default.opts.saveat)
        for saveat in (0.25, 0.0:0.25:1.0, collect(0.0:0.25:1.0))
            integ = init(prob, alg; saveat)
            @test typeof(integ) === typeof(default)
            sol = solve!(integ)
            @test sol.retcode == ReturnCode.Success
            @test sol.t == collect(0.0:0.25:1.0)

            if alg isa IDA
                fresh = init(prob, alg; saveat)
                reinit!(fresh; erase_sol = true)
                @test fresh.sol.t == [0.0]
                restarted = solve!(fresh)
                @test isequal(restarted.t, sol.t)
                @test isequal(restarted.u, sol.u)
                continue
            end

            reinit!(integ; erase_sol = true, saveat = [0.375])
            @test integ.sol.t == [0.0]
            @test solve!(integ).t == [0.0, 0.375, 1.0]

            reinit!(integ; t0 = 0.125, erase_sol = true)
            expected = saveat isa Number ? [0.125, 0.375, 0.625, 0.875, 1.0] :
                [0.125, 0.25, 0.5, 0.75, 1.0]
            restarted = solve!(integ)
            @test restarted.retcode == ReturnCode.Success
            @test restarted.t == expected
            @test restarted.u == fill([1.0], length(expected))
        end
        @test_throws ArgumentError reinit!(default; saveat = 0.0)
    end
end

f_terminate(u, p, t) = [2 * u[1]]
u_positive(u, t, integrator) = u[1] > 0
terminate_if_u_pos = DiscreteCallback(u_positive, terminate!)

prob = ODEProblem(f_terminate, [1.0], (0.0, 1.0)) # positive initial condition > positive u > Terminated
integrator = init(prob, CVODE_BDF(); callback = terminate_if_u_pos)
sol1 = solve!(integrator)
@test sol1.retcode == ReturnCode.Terminated

reinit!(integrator, [-1.0]) # negative initial condition > negative u > Success!
sol2 = solve!(integrator)
@test sol2.retcode == ReturnCode.Success

# A view of the live state changes when the solver copies it, and the first save has to match the solver
@testset "reinit! from a view of the live state: $(nameof(typeof(alg)))" for alg in (
            CVODE_BDF(), CVODE_Adams(), ARKODE(), IDA(),
        ), (save_idxs, saved) in ((nothing, [3.0, 1.0]), ([1], [3.0]))
    prob = if alg isa IDA
        DAEProblem((r, du, u, p, t) -> copyto!(r, du), [0.0, 0.0], [1.0, 3.0], (0.0, 1.0))
    else
        ODEProblem((du, u, p, t) -> fill!(du, 0.0), [1.0, 3.0], (0.0, 1.0))
    end
    integrator = init(prob, alg; save_start = true, save_idxs)
    reinit!(integrator, view(integrator.u, 2:-1:1))
    @test integrator.u == [3.0, 1.0]
    @test integrator.sol.u == [saved]
end

prob = ODEProblem(f_terminate, [-1.0], (0.0, 1.0)) # negative initial condition > negative u > Success!
integrator = init(prob, CVODE_BDF(); callback = terminate_if_u_pos)
sol3 = solve!(integrator)
@test sol3.retcode == ReturnCode.Success

# Changes made between steps and flagged with `derivative_discontinuity!` restart the solver
using Sundials: SciMLBase
function f_rate!(du, u, p, t)
    du[1] = -u[1] + p[1]
    return nothing
end
@testset "derivative_discontinuity! between steps: $label" for (label, alg) in (
        ("CVODE_BDF", CVODE_BDF()), ("CVODE_Adams", CVODE_Adams()),
        ("ARKODE implicit", ARKODE()), ("ARKODE explicit", ARKODE(Sundials.Explicit())),
    )
    # The rate drops from 2 to 0 at t = 4
    prob = ODEProblem(f_rate!, [0.0], (0.0, 8.0), [2.0])
    integrator = init(prob, alg; abstol = 1.0e-10, reltol = 1.0e-10, tstops = [4.0])
    while integrator.t < 4.0
        step!(integrator)
    end
    integrator.p[1] = 0.0
    SciMLBase.derivative_discontinuity!(integrator, true)
    solve!(integrator)
    @test integrator.sol.retcode == ReturnCode.Success
    @test integrator.u[1] ≈ 2 * (1 - exp(-4)) * exp(-4) rtol = 1.0e-6

    # A bolus of 10 at t = 4, followed by `step!` instead of `solve!`
    prob = ODEProblem(f_rate!, [0.0], (0.0, 8.0), [2.0])
    integrator = init(prob, alg; abstol = 1.0e-10, reltol = 1.0e-10, tstops = [4.0, 8.0])
    while integrator.t < 4.0
        step!(integrator)
    end
    integrator.u[1] += 10
    SciMLBase.derivative_discontinuity!(integrator, true)
    while integrator.t < 8.0
        step!(integrator)
    end
    @test integrator.u[1] ≈ 2 + (2 * (1 - exp(-4)) + 8) * exp(-4) rtol = 1.0e-6
end

@testset "Accepted steps with rejected error tests" begin
    decay!(du, u, p, t) = (du[1] = -u[1])
    half_decay!(du, u, p, t) = (du[1] = -u[1] / 2)
    residual!(r, du, u, p, t) = (r[1] = du[1] + u[1])
    ode = ODEProblem(decay!, [1.0], (0.0, 1.0))
    imex = SplitODEProblem(half_decay!, half_decay!, [1.0], (0.0, 1.0))
    dae = DAEProblem(residual!, [-1.0], [1.0], (0.0, 1.0))

    # A large first step forces error test failures. Save only accepted steps and t0.
    for (problem, alg, dt, tol) in (
            (ode, CVODE_BDF(), 0.25, 1.0e-6),
            (ode, CVODE_Adams(), 0.25, 1.0e-6),
            (ode, ARKODE(Sundials.Implicit()), 1.0, 1.0e-8),
            (imex, ARKODE(Sundials.Implicit()), 1.0, 1.0e-8),
            (ode, ARKODE(Sundials.Explicit()), 1.0, 1.0e-8),
            (dae, IDA(), 0.25, 1.0e-6),
        )
        sol = solve(problem, alg; dt, abstol = tol / 100, reltol = tol, save_everystep = true)
        @test sol.retcode == ReturnCode.Success
        @test sol.stats.nreject > 0
        @test sol.stats.naccept == length(sol.t) - 1
    end

    # IDA can fail its error tests before the first successful step.
    ramp!(r, du, u, p, t) = (r[1] = du[1] - t)
    prob = DAEProblem(ramp!, [0.0], [1.0], (0.0, 1.0))
    sol = solve(prob, IDA(); dt = 0.25, abstol = 1.0e-14, reltol = 1.0e-14)
    @test sol.retcode == ReturnCode.Unstable
    @test sol.t == [0.0]
    @test sol.stats.nreject > 0
    @test sol.stats.nnonlinconvfail == 0
    @test sol.stats.naccept == 0
end
