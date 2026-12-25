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
