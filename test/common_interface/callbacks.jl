using Sundials, Test

callback_f = function (du, u, p, t)
    du[1] = u[2]
    return du[2] = -9.81
end

condition = function (u, t, integrator) # Event when event_f(u,t,k) == 0
    return u[1]
end

affect! = nothing
affect_neg! = function (integrator)
    return integrator.u[2] = -integrator.u[2]
end

callback = ContinuousCallback(condition, affect!, affect_neg!)

u0 = [50.0, 0.0]
tspan = (0.0, 15.0)
prob = ODEProblem(callback_f, u0, tspan)

sol = solve(prob, CVODE_Adams(); callback = callback)
@test sol(4.0)[1] > 0
sol = solve(prob, CVODE_BDF(); callback = callback)
@test sol(4.0)[1] > 0

condition = function (out, u, t, integrator)
    return out[1] = u[1]
end

# DiffEqBase v7 changed the VectorContinuousCallback dispatch: `affect_neg!` is no
# longer invoked. `affect!` now receives the full `simultaneous_events::Vector{Int8}`
# (entries `+1` upcrossing, `-1` downcrossing, `0` no event); a non-`nothing`
# `affect_neg!` is only used to gate downcrossing *detection*.
# Tracked upstream: https://github.com/SciML/OrdinaryDiffEq.jl/issues/3613
affect! = function (integrator, sims)
    return if sims[1] != 0
        integrator.u[2] = -integrator.u[2]
    end
end

callback = VectorContinuousCallback(condition, affect!, 1)
sol = solve(prob, CVODE_Adams(); callback = callback)
@test sol(4.0)[1] > 0
sol = solve(prob, CVODE_BDF(); callback = callback)
@test sol(4.0)[1] > 0

u0 = [1.0, 0.0]
function fun2(du, u, p, t)
    du[2] = -u[1]
    return du[1] = u[2]
end
tspan = (0.0, 10.0)
prob = ODEProblem(fun2, u0, tspan)

function condition2(u, t, integrator)
    return get_du(integrator)[1] > 0
end
affect2!(integrator) = terminate!(integrator)
times_finalize_called = 0
cb = DiscreteCallback(condition2, affect2!, finalize = (args...) -> global times_finalize_called += 1)
sol = solve(prob, CVODE_BDF(); callback = cb)
@test sol.t[end] < 3.5
@test times_finalize_called == 1

condition3(u, t, integrator) = u[2]
affect3!(integrator) = terminate!(integrator)
cb = ContinuousCallback(condition3, affect3!)
sol = solve(prob, CVODE_Adams(); callback = cb, abstol = 1.0e-12, reltol = 1.0e-12)
@test sol.t[end] ≈ pi

# test that a BitVector in combination with callback gets converted to a NVector correctly
fbv = function (out, du, u, p, t)
    out[1] = -p[1] * u[1] + p[3] * u[2] * u[3] - du[1]
    out[2] = +p[1] * u[1] - p[2] * u[2]^2 - p[3] * u[2] * u[3] - du[2]
    return out[3] = u[1] + u[2] + u[3] - p[4]
end
u₀ = [1.0, 0, 0]
du₀ = [0.0, 0.0, 0.0]
p = [0.04, 3.0e7, 1.0e4, 1.0]
tspan = (0.0, 100.0)
differential_vars = BitVector([true, true, false])
bvcond(u, t, integrator) = t - round(t)
bvaffect!(integrator) = integrator.p[4] = 2.0
cb = ContinuousCallback(bvcond, bvaffect!; initializealg = Sundials.BrownFullBasicInit())
prob = DAEProblem(fbv, du₀, u₀, tspan, p, differential_vars = differential_vars)
sol = solve(prob, IDA(), callback = cb, tstops = [50.0], abstol = 1.0e-12, reltol = 1.0e-12, initializealg = Sundials.BrownFullBasicInit())
@test sol.t[end] ≈ 100.0

# Test that SubArrays are not allowed as outputs to the integrator
u_out = similar(u₀)
cb = DiscreteCallback(Returns(true), integ -> integ(@view(u_out[2:2]), integ.t))
prob = DAEProblem(fbv, du₀, u₀, tspan, p, differential_vars = differential_vars)
@test_throws ArgumentError solve(prob, IDA(), initializealg = Sundials.BrownFullBasicInit(), callback = cb)

# https://github.com/SciML/Sundials.jl/issues/232
@testset "ContinuousCallback on matrix state" begin
    I_ = 6.0
    function fmat(du, u, p, t)
        du[1, 1] = -u[1, 1] + I_
        du[1, 2] = -u[1, 2]
        du[2, 1] = -0.9 * u[2, 1] + I_
        return du[2, 2] = -u[2, 2]
    end
    u0m = zeros(2, 2)
    Th = 5.0
    Reset = 0.0
    Reset2 = 1.0
    nfired = Ref(0)
    conditionm(u, t, integrator) = maximum(u[:, 1]) - Th
    function affectm!(integrator)
        nfired[] += 1
        u = integrator.u
        maxidx = findmax(u[:, 1])[2]
        u[maxidx, 1] = Reset
        u[maxidx, 2] = u[maxidx, 2] + Reset2
        return nothing
    end
    cbm = ContinuousCallback(conditionm, affectm!, nothing)
    probm = ODEProblem(fmat, u0m, (0.0, 10.0))
    sol = solve(probm, CVODE_BDF(), callback = cbm)
    @test sol.retcode == ReturnCode.Success
    @test nfired[] > 0
end

@testset "Callback initialization honors initialize_save" begin
    function initialize_save_callback!(cb, u, t, integrator)
        integrator.u[1] = 9.0
        return nothing
    end
    callback = DiscreteCallback(
        (u, t, integrator) -> false, integrator -> nothing;
        initialize = initialize_save_callback!, save_positions = (false, true)
    )
    prob = ODEProblem((du, u, p, t) -> (du[1] = 0.0; nothing), [1.0], (0.0, 1.0))
    for alg in (CVODE_BDF(), CVODE_Adams()), save_start in (false, true),
            initialize_save in (false, true)
        integ = init(
            prob, alg; callback, save_start, initialize_save,
            save_everystep = false, save_end = true
        )
        expected_u = Vector{Float64}[]
        save_start && push!(expected_u, [1.0])
        initialize_save && push!(expected_u, [9.0])
        @test integ.u == [9.0]
        @test integ.sol.u == expected_u
        @test integ.sol.t == zeros(length(expected_u))
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test last(sol.u) == [9.0]
    end
    for alg in (CVODE_BDF(), CVODE_Adams())
        integ = init(prob, alg; callback, save_start = false, save_everystep = false)
        @test integ.sol.u == [[9.0]]
    end
end
