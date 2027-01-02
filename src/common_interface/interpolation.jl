struct NativeHistory{U}
    steps::Vector{Tuple{Int, Int}} # order and coefficient offset for each saved interval
    coefficients::Vector{U}
end

# Keep the ordinary BasicInterpolation for non-dense solutions, exact saves,
# sensitivity mode and the cubic part of the native polynomial. The two
# interpolants share t, u and du, and keep the same type across save options.
struct NativeGrid{T, I, U} <: AbstractVector{T}
    base::I
    history::Union{Nothing, NativeHistory{U}}
end
Base.size(grid::NativeGrid) = size(grid.base.t)
Base.getindex(grid::NativeGrid, i::Int) = grid.base.t[i]
Base.IndexStyle(::Type{<:NativeGrid}) = IndexLinear()

const SundialsInterpolation = SciMLBase.BasicInterpolation{T, U, D} where {T <: NativeGrid, U, D}

function ode_interpolation(alg, t, u, du, dense, regular)
    base = SciMLBase.BasicInterpolation(t, u, du, dense)
    high_order = if alg isa CVODE_Adams
        alg.max_order > 4
    elseif alg isa ARKODE && alg.stiffness == Explicit() && alg.etable === nothing
        alg.order > 4 && alg.dense_order > 3
    else
        return base
    end
    history = dense && regular && high_order ?
        NativeHistory(Tuple{Int, Int}[], similar(du, 0)) : nothing
    grid = NativeGrid{eltype(t), typeof(base), eltype(du)}(base, history)
    return SciMLBase.BasicInterpolation(grid, u, du, dense)
end

function SciMLBase.interp_summary(id::SundialsInterpolation)
    return id.t.history !== nothing ? "Native SUNDIALS dense output" : SciMLBase.interp_summary(id.t.base)
end

reset_native_steps!(id) = nothing
function reset_native_steps!(id::SundialsInterpolation)
    history = id.t.history
    history === nothing && return nothing
    empty!(history.steps)
    empty!(history.coefficients)
    return nothing
end

function native_order(integrator::CVODEIntegrator)
    q = Ref{Cint}()
    flag = CVodeGetLastOrder(integrator.mem, q)
    flag == 0 || error(lazy"CVodeGetLastOrder failed with code $flag")
    return Int(q[])
end
native_order(integrator::ARKODEIntegrator) = min(5, integrator.alg.dense_order, integrator.alg.order - 1)

native_derivative!(i::CVODEIntegrator, k, nv) = CVodeGetDky(i.mem, i.t, Cint(k), nv)
native_derivative!(i::ARKODEIntegrator, k, nv) = ERKStepGetDky(i.mem, i.t, Cint(k), nv)

# GetDky is valid only on the latest successful internal step. Reuse the
# integrator scratch vector, projecting each derivative before retaining it.
save_native_step!(id, integrator, uType) = nothing
function save_native_step!(id::SundialsInterpolation, integrator, uType)
    grid = id.t
    history = grid.history
    history !== nothing && integrator.flag >= 0 || return nothing
    i = length(grid)
    i >= 2 || return nothing
    while length(history.steps) < i - 2
        push!(history.steps, (0, 0))
    end
    if grid[i - 1] != integrator.tprev || grid[i] == grid[i - 1] || integrator.u_modified
        push!(history.steps, (0, 0))
        return nothing
    end
    q = native_order(integrator)
    offset = length(history.coefficients)
    if q > 3
        tmp = integrator.tmp
        with_interpolation_nvector(vec(tmp), integrator.ctx_handle) do nv
            for k in 4:q
                flag = native_derivative!(integrator, k, nv)
                flag == 0 || error(lazy"GetDky failed for derivative $k with code $flag")
                save_value!(history.coefficients, tmp, uType, integrator.opts.save_idxs)
            end
            return nothing
        end
    end
    push!(history.steps, (q, offset))
    return nothing
end

# With θ = (t - tₙ)/h, a native polynomial of degree q >= 3 is fixed by
# its endpoint values and slopes and the q-3 derivatives of orders 4:q
# at tₙ. Subtract the cubic Hermite part of each θ^k, so the remaining
# contribution and its first derivative vanish at both ends.
@inline function residual_weight(θ, k, ::Val{D}) where {D}
    a = 3 - k
    b = 2 - k
    sign = isodd(k) ? -1 : 1
    if D == 0
        return θ^k - sign * θ^2 * (a + θ * b)
    elseif D == 1
        return k * θ^(k - 1) - sign * θ * (2 * a + 3 * θ * b)
    elseif D == 2
        return k * (k - 1) * θ^(k - 2) - sign * (2 * a + 6 * θ * b)
    else
        return k * (k - 1) * (k - 2) * θ^(k - 3) - sign * 6 * b
    end
end

select_components(a, ::Nothing) = a
select_components(a, idxs::Number) = a[idxs]
select_components(a, idxs) = view(a, idxs)

# Adams starts at degree one. Its left derivative may disagree with the
# previous step. At degree two the derivative varies linearly.
@inline function low_order(y, v, w, θ, h, q, ::Val{D}) where {D}
    Δ = q == 1 ? zero(w) : w - v
    D == 0 && return y + h * θ * (w + θ * Δ / 2)
    D == 1 && return w + θ * Δ
    D == 2 && return Δ / h
    return zero(w)
end

@inline function add_term(val, weight, derivative, inplace)
    # The cubic's third derivative is constant, so its buffer can lack
    # the dual part of the query time carried by higher-order terms.
    if !inplace && promote_type(eltype(val), typeof(weight)) !== eltype(val)
        return val .+ weight .* derivative
    elseif val isa StridedArray && derivative isa StridedArray
        @inbounds @simd for j in eachindex(val, derivative)
            val[j] += weight * derivative[j]
        end
        return val
    elseif inplace || ismutable(val)
        val .+= weight .* derivative
        return val
    end
    return val .+ weight .* derivative
end

function add_correction!(val, id::SundialsInterpolation, tval, idxs, deriv::Val{D}, inplace = false) where {D}
    grid = id.t
    history = grid.history
    history === nothing && return val
    t = grid.base.t
    i = max(2, searchsortedfirst(t, tval; rev = t[end] < t[1]))
    i - 1 <= length(history.steps) || return val
    D == 0 && (tval == t[i] || tval == t[i - 1]) && return val
    q, offset = history.steps[i - 1]
    (q == 0 || q == 3) && return val
    h = t[i] - t[i - 1]
    θ = (tval - t[i]) / h
    if q < 3
        y = select_components(id.u[i], idxs)
        v = select_components(id.du[i - 1], idxs)
        w = select_components(id.du[i], idxs)
        if val isa StridedArray && y isa StridedArray && v isa StridedArray && w isa StridedArray
            @inbounds @simd for j in eachindex(val, y, v, w)
                val[j] = low_order(y[j], v[j], w[j], θ, h, q, deriv)
            end
            return val
        elseif inplace || ismutable(val)
            val .= low_order.(y, v, w, θ, h, q, Ref(deriv))
            return val
        end
        return low_order.(y, v, w, θ, h, q, Ref(deriv))
    end
    scale = h^(4 - D) / 24
    for k in 4:q
        weight = scale * residual_weight(θ, k, deriv)
        data = select_components(history.coefficients[offset + k - 3], idxs)
        val = add_term(val, weight, data, inplace)
        scale *= h / (k + 1)
    end
    return val
end

function base_interpolation(id::SundialsInterpolation)
    base = id.t.base
    return id.sensitivitymode ? SciMLBase.enable_interpolation_sensitivitymode(base) : base
end

# A batch can be reused as a destination for another query. At a saved
# time the scalar interpolator may return the saved state itself.
function batch_sample(id, t, idxs, deriv, p, continuity)
    val = id(t, idxs, deriv, p, continuity)
    if deriv === Val{0} && idxs === nothing && val isa AbstractArray
        ts = id.t
        insorted(t, ts; rev = ts[end] < ts[1]) && return copy(val)
    end
    return val
end

function (id::SundialsInterpolation)(
        tvals, idxs, deriv, p, continuity::Symbol = :left
    )
    base = base_interpolation(id)
    if id.t.history !== nothing && !(tvals isa Number)
        # A correction can promote the result beyond the saved state type.
        vals = map(t -> batch_sample(id, t, idxs, deriv, p, continuity), tvals)
        return DiffEqArray(vals, tvals)
    end
    val = base(tvals, idxs, deriv, p, continuity)
    return add_correction!(val, id, tvals, idxs, deriv())
end

function (id::SundialsInterpolation)(
        out, tvals, idxs, deriv, p, continuity::Symbol = :left
    )
    base = base_interpolation(id)
    id.t.history === nothing && return base(out, tvals, idxs, deriv, p, continuity)
    if tvals isa Number
        ret = base(out, tvals, idxs, deriv, p, continuity)
        add_correction!(out, id, tvals, idxs, deriv(), true)
        return ret
    end
    # Finish each sample before the next one can reuse its destination.
    for j in eachindex(tvals)
        if eltype(id.u) <: Number || (out isa AbstractArray && !isassigned(out, j)) ||
                !(out[j] isa AbstractArray)
            out[j] = batch_sample(id, tvals[j], idxs, deriv, p, continuity)
        else
            id(out[j], tvals[j], idxs, deriv, p, continuity)
        end
    end
    return nothing
end
